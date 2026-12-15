<#
  Checks that an upstream binary is the vendor's before a package is built from it.

  The updaters call these from au_BeforeUpdate, which AU runs only when it found a
  newer version and before it rewrites any file or packs. A throw there ends the
  run without a .nupkg.

  This module imports no other module. GitHubRelease.psm1 imports ChocoUpdate.psm1
  again with -Force inside its own scope, which removes the caller's import of
  ChocoUpdate; a module with no nested imports keeps its exports visible to every
  update.ps1, whatever else it imports.

  Two kinds of failure, kept apart on purpose:

  - A verdict: the file was looked at and is not what it should be (its
    signature, its signer, its version resource, its attestation). Thrown as
    [System.Security.SecurityException] and recorded, so the scheduled runs do not
    download the same rejected file again every 5 minutes.
  - Anything else: a failed download, a hash that does not match what upstream
    names (see Save-UpstreamFile), a missing tool, a gh or API error. Thrown as
    another exception type and not recorded, so a passing outage does not block a
    genuine release.

  The records come in through $env:UPSTREAM_CHECK_FAILURES, which the workflow fills
  with 'records:' followed by 'key=message' entries joined by ';'. The prefix is
  always there, because Windows cannot tell an empty variable from an unset one.
  New records are written as files under $env:UPSTREAM_CHECK_FAILURES_DIR.
#>

$script:UserAgent          = 'Mozilla/5.0'
$script:RetryDelaysSeconds = @(5, 15, 30)
$script:RecordListPrefix   = 'records:'

# Authenticode statuses that are a property of the file, not of the moment.
$script:FileSignatureVerdicts = @('NotSigned', 'HashMismatch', 'Incompatible', 'NotSupportedFileFormat')

# The X.500 attribute OIDs of the subject fields that are pinned.
$script:SubjectOids = [ordered]@{ CN = '2.5.4.3'; O = '2.5.4.10'; S = '2.5.4.8'; C = '2.5.4.6' }

function New-Verdict([string] $Message) {
    return [System.Security.SecurityException]::new($Message)
}

function Get-FileHashHex {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][ValidateSet('SHA256', 'SHA512')][string] $Algorithm
    )

    return (Get-FileHash -LiteralPath $Path -Algorithm $Algorithm).Hash.ToLowerInvariant()
}

<#
  Downloads $Uri to a new temporary file and returns its path. With -ExpectedHash,
  a file that hashes differently counts as a failed attempt. Retries add a
  cache-busting query and no-cache headers, as Get-ValidatedContent does, so a
  cache that kept a broken copy is bypassed. A mismatch that lasts is still not a
  verdict: a truncated body, an interstitial page, or a cache that ignores the
  query and serves the file upstream just replaced all look the same, and a
  record keyed on the hash upstream names would block the genuine file.
#>
function Save-UpstreamFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Uri,
        [Parameter(Mandatory)][string] $What,
        [string] $ExpectedHash,
        [ValidateSet('SHA256', 'SHA512')][string] $Algorithm = 'SHA256'
    )

    $extension   = [System.IO.Path]::GetExtension(([uri]$Uri).AbsolutePath)
    $attempts    = $script:RetryDelaysSeconds.Count + 1
    $lastProblem = 'no attempt was made'

    for ($i = 0; $i -lt $attempts; $i++) {
        if ($i -gt 0) {
            $delay = $script:RetryDelaysSeconds[$i - 1]
            Write-Host "  $What not downloaded ($lastProblem); retrying in ${delay}s [$($i + 1)/$attempts]"
            Start-Sleep -Seconds $delay
        }

        $requestUri     = $Uri
        $requestHeaders = @{ 'User-Agent' = $script:UserAgent }
        if ($i -gt 0) {
            $separator      = if ($Uri.Contains('?')) { '&' } else { '?' }
            $requestUri     = "$Uri$separator" + 'cb=' + [guid]::NewGuid().ToString('N')
            $requestHeaders += @{ 'Cache-Control' = 'no-cache'; 'Pragma' = 'no-cache' }
        }

        $path = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N') + $extension)
        $savedProgress = $ProgressPreference
        try {
            # The progress bar slows Invoke-WebRequest down several times over.
            $ProgressPreference = 'SilentlyContinue'
            Invoke-WebRequest -Uri $requestUri -OutFile $path -Headers $requestHeaders -UseBasicParsing
        } catch {
            Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
            $lastProblem = "request failed: $($_.Exception.Message)"
            continue
        } finally {
            $ProgressPreference = $savedProgress
        }

        if (-not $ExpectedHash) { return $path }

        $actual = Get-FileHashHex -Path $path -Algorithm $Algorithm
        if ($actual -eq $ExpectedHash.ToLowerInvariant()) { return $path }

        Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        $lastProblem = "$Algorithm is $actual, upstream names $($ExpectedHash.ToLowerInvariant())"
    }

    throw [System.Net.WebException]::new("Could not download $What from $Uri after $attempts attempts. Last problem: $lastProblem")
}

<#
  Requires a valid Authenticode signature whose signer certificate carries exactly
  the pinned CN, O, S and C. The subject is read field by field rather than as a
  string, so a value containing a comma cannot pose as another field. L, the
  serial, the issuing CA and the EV fields are left out so that a certificate
  renewal or an office move does not fail the check while the legal entity stays.
#>
function Assert-AuthenticodeSigner {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]    $Path,
        [Parameter(Mandatory)][hashtable] $Subject
    )

    if (-not $IsWindows) {
        throw [System.PlatformNotSupportedException]::new("Authenticode signatures can be checked only on Windows; $Path is not packaged without the check.")
    }
    foreach ($field in $script:SubjectOids.Keys) {
        if (-not $Subject.ContainsKey($field)) { throw [System.ArgumentException]::new("The pinned subject has no $field.") }
    }

    # Only statuses that describe the file itself are verdicts. UnknownError and
    # NotTrusted also come from a revocation server that did not answer or a
    # certificate chain that could not be built at the moment, so they fail the
    # run without a record, and the next run checks the file again.
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid') {
        $message = "$Path has Authenticode status $($signature.Status), expected Valid ($($signature.StatusMessage))"
        if ("$($signature.Status)" -in $script:FileSignatureVerdicts) { throw (New-Verdict $message) }
        throw [System.InvalidOperationException]::new($message)
    }

    $certificate = $signature.SignerCertificate
    $rdns = @($certificate.SubjectName.EnumerateRelativeDistinguishedNames())
    if (@($rdns | Where-Object { $_.HasMultipleElements }).Count -gt 0) {
        throw (New-Verdict "$Path is signed by a certificate whose subject has a multi-valued field: $($certificate.Subject)")
    }

    foreach ($field in $script:SubjectOids.Keys) {
        $oid   = $script:SubjectOids[$field]
        $found = @($rdns | Where-Object { $_.GetSingleElementType().Value -eq $oid } | ForEach-Object { $_.GetSingleElementValue() })
        if ($found.Count -ne 1 -or -not ($found[0] -ceq $Subject[$field])) {
            throw (New-Verdict "$Path is signed with $field = '$($found -join "', '")', expected '$($Subject[$field])' (signer: $($certificate.Subject))")
        }
    }
}

<#
  Requires the version resource to name the version and product being packaged.
  The resource lies inside the signed content, so an older genuine installer, or
  another product of the same publisher, offered under a newer version fails here.
#>
function Assert-ProductInfo {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $Version,
        [Parameter(Mandatory)][string] $ProductName
    )

    $info = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($Path)

    $productVersion = "$($info.ProductVersion)".Trim()
    if (-not ($productVersion -ceq $Version)) {
        throw (New-Verdict "$Path has ProductVersion '$productVersion', expected '$Version'")
    }

    $name = "$($info.ProductName)".Trim()
    if (-not ($name -ceq $ProductName)) {
        throw (New-Verdict "$Path has ProductName '$name', expected '$ProductName'")
    }
}

# The installers do not name their architecture in anything signed, so the one
# check left is that the same file is not packaged as both.
function Assert-DistinctHashes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Hash64,
        [Parameter(Mandatory)][string] $HashArm64
    )

    if ($Hash64 -eq $HashArm64) {
        throw (New-Verdict "The x64 and arm64 files are the same file ($($Hash64.ToLowerInvariant()))")
    }
}

<#
  Requires a GitHub attestation for the file. gh checks only that the attestation
  is genuine and comes from $Repo; whatever else makes it fail (no attestation
  yet, a token that cannot read them, another signer, a network error) is not a
  verdict, because its messages do not tell these apart. The policy is then read
  from gh's JSON, and a genuine attestation that breaks it is a verdict. One
  attestation has to:

  - come from $SignerWorkflow at $SourceRef, on a GitHub-hosted runner, with
    GitHub Actions as the OIDC issuer;
  - have been built on a 'push' (a workflow_dispatch run can attest whatever
    bytes sit in a draft release);
  - names this file, by its digest, as $AssetName (one provenance covers every
    asset of a release, so the name is what ties the file to its architecture);
  - comes from a commit that $Branch contains (a tag on a commit pushed elsewhere
    builds and attests just as well).
#>
function Assert-GitHubAttestation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $Sha256,
        [Parameter(Mandatory)][string] $AssetName,
        [Parameter(Mandatory)][string] $Repo,
        [Parameter(Mandatory)][string] $SignerWorkflow,
        [Parameter(Mandatory)][string] $SourceRef,
        [Parameter(Mandatory)][string] $Branch
    )

    $gh = Get-Command gh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $gh) {
        throw [System.IO.FileNotFoundException]::new("gh was not found on PATH; it is needed to check the attestations of $AssetName.")
    }

    $stderrFile = [System.IO.Path]::GetTempFileName()
    try {
        $stdout = & $gh.Source attestation verify $Path --repo $Repo --format json 2> $stderrFile
        # PowerShell does not stop on a native command's exit code; read it here.
        $code   = $LASTEXITCODE
        $stderr = Get-Content -Raw -LiteralPath $stderrFile
    } finally {
        Remove-Item -LiteralPath $stderrFile -Force -ErrorAction SilentlyContinue
    }
    $output = ((@($stdout) -join "`n") + "`n" + $stderr).Trim()

    if ($code -ne 0) {
        throw [System.InvalidOperationException]::new("gh attestation verify failed for $AssetName (exit $code): $output")
    }

    try {
        $results = @((@($stdout) -join "`n") | ConvertFrom-Json)
    } catch {
        throw [System.InvalidOperationException]::new("Could not read gh's JSON for $AssetName : $($_.Exception.Message)")
    }

    # A gh that prints its JSON in another shape would otherwise fail every
    # attestation on empty fields and record a genuine release.
    $readable = @($results | Where-Object {
        $c = $_.verificationResult.signature.certificate
        "$($c.issuer)" -and "$($c.buildSignerURI)" -and "$($c.sourceRepositoryRef)" -and "$($c.buildTrigger)" -and
            @($_.verificationResult.statement.subject).Count -gt 0
    })
    if ($readable.Count -eq 0) {
        throw [System.InvalidOperationException]::new("gh's JSON for $AssetName has none of the fields the policy reads; has its output format changed? $((@($stdout) -join ' '))")
    }

    $signer     = "https://github.com/$SignerWorkflow@$SourceRef"
    $seen       = @()
    $candidates = @()
    foreach ($result in $results) {
        $certificate = $result.verificationResult.signature.certificate
        $names = @($result.verificationResult.statement.subject |
            Where-Object { "$($_.digest.sha256)" -eq $Sha256 } | ForEach-Object { "$($_.name)" })
        $seen += "signer '$($certificate.buildSignerURI)', ref '$($certificate.sourceRepositoryRef)', runner '$($certificate.runnerEnvironment)', trigger '$($certificate.buildTrigger)', names '$($names -join "', '")'"
        $named = @($names | Where-Object { $_ -ceq $AssetName -or $_ -ceq "./$AssetName" })
        if ("$($certificate.issuer)" -ceq 'https://token.actions.githubusercontent.com' -and
            "$($certificate.buildSignerURI)" -ceq $signer -and
            "$($certificate.sourceRepositoryURI)" -ceq "https://github.com/$Repo" -and
            "$($certificate.sourceRepositoryRef)" -ceq $SourceRef -and
            "$($certificate.runnerEnvironment)" -ceq 'github-hosted' -and
            "$($certificate.buildTrigger)" -ceq 'push' -and
            $named.Count -gt 0) {
            $candidates += "$($certificate.sourceRepositoryDigest)"
        }
    }
    if ($candidates.Count -eq 0) {
        throw (New-Verdict "$AssetName ($Sha256) has no attestation from $signer on a GitHub-hosted runner, built on a push, that names it; found: $($seen -join '; ')")
    }

    $lastStatus = "no attestation names a full commit SHA ($($candidates -join ', '))"
    foreach ($commit in $candidates) {
        if ($commit -notmatch '^[0-9a-f]{40}\z') { continue }
        $stderrFile = [System.IO.Path]::GetTempFileName()
        try {
            $status = & $gh.Source api "repos/$Repo/compare/$commit...$Branch" --jq .status 2> $stderrFile
            $code   = $LASTEXITCODE
            $stderr = Get-Content -Raw -LiteralPath $stderrFile
        } finally {
            Remove-Item -LiteralPath $stderrFile -Force -ErrorAction SilentlyContinue
        }
        if ($code -ne 0) {
            throw [System.InvalidOperationException]::new("gh api could not compare $commit with $Branch of $Repo (exit $code): $((@($status) | ForEach-Object { "$_" }) -join ' ') $stderr".Trim())
        }
        $status = (@($status) | ForEach-Object { "$_" }) -join ''
        $status = $status.Trim()
        if ($status -ceq 'ahead' -or $status -ceq 'identical') { return }
        $lastStatus = "$commit is '$status' against $Branch"
    }
    throw (New-Verdict "$AssetName was built from a commit that $Branch of $Repo does not contain: $lastStatus")
}

<#
  The file name of a failure record. The hash part is the start of the hash that
  upstream names for the file, or of the SHA-256 of whatever identifies it when
  upstream names no hash (a URL), so the name is always safe as a file name.
#>
function Get-FailureRecordKey {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $PackageId,
        [Parameter(Mandatory)][string] $Version,
        [Parameter(Mandatory)][string] $Arch,
        [Parameter(Mandatory)][string] $UpstreamHash
    )

    $hash = $UpstreamHash.ToLowerInvariant()
    if ($hash -notmatch '^[0-9a-f]{16,}$') {
        $hash = [System.Convert]::ToHexString(
            [System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($UpstreamHash))
        ).ToLowerInvariant()
    }
    return '{0}_{1}_{2}_{3}.txt' -f $PackageId.ToLowerInvariant(), $Version, $Arch.ToLowerInvariant(), $hash.Substring(0, 16)
}

<#
  Throws the earlier verdict when any of the files about to be downloaded already
  failed. Called once for all architectures before the first download, so a record
  for one architecture also saves the download of the other.
#>
function Assert-NoRecordedFailure {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]      $PackageId,
        [Parameter(Mandatory)][string]      $Version,
        [Parameter(Mandatory)][hashtable[]] $Checks
    )

    $list = $env:UPSTREAM_CHECK_FAILURES
    if (-not $list) {
        if ($env:GITHUB_ACTIONS -eq 'true') {
            throw [System.InvalidOperationException]::new("UPSTREAM_CHECK_FAILURES is not set. The workflow passes the failure records in it, as '$script:RecordListPrefix' when there are none.")
        }
        return
    }
    if (-not $list.StartsWith($script:RecordListPrefix)) {
        throw [System.InvalidOperationException]::new("UPSTREAM_CHECK_FAILURES does not start with '$script:RecordListPrefix'.")
    }

    $records = @{}
    foreach ($entry in $list.Substring($script:RecordListPrefix.Length).Split(';', [System.StringSplitOptions]::RemoveEmptyEntries)) {
        $parts = $entry.Split('=', 2)
        $records[$parts[0]] = if ($parts.Count -gt 1) { $parts[1] } else { '' }
    }

    foreach ($check in $Checks) {
        $key = Get-FailureRecordKey -PackageId $PackageId -Version $Version -Arch $check.Arch -UpstreamHash $check.UpstreamHash
        if ($records.ContainsKey($key)) {
            throw (New-Verdict "$($records[$key]) (recorded failure, not downloaded again)")
        }
    }
}

function Write-VerificationFailure {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $PackageId,
        [Parameter(Mandatory)][string] $Version,
        [Parameter(Mandatory)][string] $Arch,
        [Parameter(Mandatory)][string] $UpstreamHash,
        [Parameter(Mandatory)][string] $Message
    )

    $dir = $env:UPSTREAM_CHECK_FAILURES_DIR
    if (-not $dir) { return }

    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $key = Get-FailureRecordKey -PackageId $PackageId -Version $Version -Arch $Arch -UpstreamHash $UpstreamHash
    # One line without the list's separators, so it travels in the record list as is.
    $line = ($Message -replace '[\r\n;=]+', ' ').Trim()
    Set-Content -LiteralPath (Join-Path $dir $key) -Value $line -NoNewline
}

# A verdict message names the upstream URL instead of the temporary file, so a
# record keeps the reason within its length limit and says which file failed.
function Get-VerdictMessage([string] $Url, [string] $Path, [System.Exception] $Exception) {
    $text = $Exception.Message
    if ($Path) { $text = $text.Replace($Path, 'the download') }
    return "${Url}: $text"
}

<#
  Downloads one installer, checks it, and returns its hash for the package. A
  verdict is recorded and rethrown; any other failure is rethrown unrecorded.
#>
function Invoke-InstallerVerification {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]    $PackageId,
        [Parameter(Mandatory)][string]    $Version,
        [Parameter(Mandatory)][string]    $Arch,
        [Parameter(Mandatory)][string]    $Url,
        [Parameter(Mandatory)][string]    $ExpectedHash,
        [Parameter(Mandatory)][ValidateSet('SHA256', 'SHA512')][string] $Algorithm,
        [Parameter(Mandatory)][hashtable] $Subject,
        [Parameter(Mandatory)][string]    $ProductName
    )

    $path = $null
    try {
        $path = Save-UpstreamFile -Uri $Url -What "the $PackageId $Version $Arch installer" -ExpectedHash $ExpectedHash -Algorithm $Algorithm
        Assert-AuthenticodeSigner -Path $path -Subject $Subject
        Assert-ProductInfo -Path $path -Version $Version -ProductName $ProductName
        return $ExpectedHash.ToLowerInvariant()
    } catch [System.Security.SecurityException] {
        $message = Get-VerdictMessage -Url $Url -Path $path -Exception $_.Exception
        Write-VerificationFailure -PackageId $PackageId -Version $Version -Arch $Arch -UpstreamHash $ExpectedHash -Message $message
        throw (New-Verdict $message)
    } finally {
        if ($path) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    }
}

<#
  Downloads one release asset, checks its GitHub attestation, and returns its
  SHA-256 for the package. -ExpectedHash is the asset digest when the release
  publishes one. Verdicts are recorded as in Invoke-InstallerVerification.
#>
function Invoke-AttestedDownloadVerification {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $PackageId,
        [Parameter(Mandatory)][string] $Version,
        [Parameter(Mandatory)][string] $Arch,
        [Parameter(Mandatory)][string] $Url,
        [string]                       $ExpectedHash,
        [Parameter(Mandatory)][string] $AssetName,
        [Parameter(Mandatory)][string] $Repo,
        [Parameter(Mandatory)][string] $SignerWorkflow,
        [Parameter(Mandatory)][string] $SourceRef,
        [Parameter(Mandatory)][string] $Branch
    )

    $upstreamHash = if ($ExpectedHash) { $ExpectedHash } else { $Url }
    $path = $null
    try {
        $path   = Save-UpstreamFile -Uri $Url -What "the $PackageId $Version $Arch asset" -ExpectedHash $ExpectedHash -Algorithm SHA256
        $sha256 = Get-FileHashHex -Path $path -Algorithm SHA256
        Assert-GitHubAttestation -Path $path -Sha256 $sha256 -AssetName $AssetName -Repo $Repo `
            -SignerWorkflow $SignerWorkflow -SourceRef $SourceRef -Branch $Branch
        return $sha256
    } catch [System.Security.SecurityException] {
        $message = Get-VerdictMessage -Url $Url -Path $path -Exception $_.Exception
        Write-VerificationFailure -PackageId $PackageId -Version $Version -Arch $Arch -UpstreamHash $upstreamHash -Message $message
        throw (New-Verdict $message)
    } finally {
        if ($path) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    }
}

Export-ModuleMember -Function Save-UpstreamFile, Get-FileHashHex, Assert-AuthenticodeSigner, Assert-ProductInfo,
    Assert-DistinctHashes, Assert-GitHubAttestation, Get-FailureRecordKey, Assert-NoRecordedFailure,
    Write-VerificationFailure, Invoke-InstallerVerification, Invoke-AttestedDownloadVerification
