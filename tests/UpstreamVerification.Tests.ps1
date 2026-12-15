BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../scripts/UpstreamVerification.psm1') -Force

    # A file this test process can trust to be Authenticode-signed on Windows:
    # the running pwsh.exe, signed by Microsoft.
    $script:signed = (Get-Process -Id $PID).Path

    # Runs the script block and returns the exception it throws, or $null.
    function Get-ThrownException([scriptblock] $Block) {
        try { & $Block; return $null } catch { return $_.Exception }
    }
}

Describe 'Assert-AuthenticodeSigner on Windows' -Skip:(-not $IsWindows) {
    It 'passes for the pinned Microsoft signer' {
        { Assert-AuthenticodeSigner -Path $script:signed -Subject @{
            CN = 'Microsoft Corporation'; O = 'Microsoft Corporation'; S = 'Washington'; C = 'US' } } |
            Should -Not -Throw
    }

    It 'rejects a wrong state as a verdict' {
        $e = Get-ThrownException { Assert-AuthenticodeSigner -Path $script:signed -Subject @{
            CN = 'Microsoft Corporation'; O = 'Microsoft Corporation'; S = 'California'; C = 'US' } }
        $e | Should -BeOfType ([System.Security.SecurityException])
        $e.Message | Should -BeLike '*Washington*'
    }

    It 'rejects an unsigned file as a verdict' {
        # A real PE with its certificate table removed: a file that is not a PE at
        # all comes back as UnknownError, not NotSigned.
        $file  = Join-Path $TestDrive 'unsigned.exe'
        $bytes = [System.IO.File]::ReadAllBytes($script:signed)
        $optionalHeader = [System.BitConverter]::ToInt32($bytes, 0x3C) + 24
        $isPe32Plus     = [System.BitConverter]::ToUInt16($bytes, $optionalHeader) -eq 0x20B
        $securityEntry  = $optionalHeader + $(if ($isPe32Plus) { 144 } else { 128 })
        [System.Array]::Clear($bytes, $securityEntry, 8)
        [System.IO.File]::WriteAllBytes($file, $bytes)
        $e = Get-ThrownException { Assert-AuthenticodeSigner -Path $file -Subject @{
            CN = 'Microsoft Corporation'; O = 'Microsoft Corporation'; S = 'Washington'; C = 'US' } }
        $e | Should -BeOfType ([System.Security.SecurityException])
        $e.Message | Should -BeLike '*Valid*'
    }
}

Describe 'Assert-AuthenticodeSigner on an outage' -Skip:(-not $IsWindows) {
    It 'does not treat an unknown status as a verdict' {
        Mock -ModuleName UpstreamVerification Get-AuthenticodeSignature {
            [pscustomobject]@{ Status = 'UnknownError'; StatusMessage = 'The revocation server was offline' }
        }
        $e = Get-ThrownException { Assert-AuthenticodeSigner -Path $script:signed -Subject @{
            CN = 'Microsoft Corporation'; O = 'Microsoft Corporation'; S = 'Washington'; C = 'US' } }
        $e | Should -Not -BeOfType ([System.Security.SecurityException])
        $e.Message | Should -BeLike '*UnknownError*'
    }
}

Describe 'Assert-AuthenticodeSigner elsewhere' -Skip:$IsWindows {
    It 'throws instead of skipping, and not as a verdict' {
        $e = Get-ThrownException { Assert-AuthenticodeSigner -Path $script:signed -Subject @{
            CN = 'x'; O = 'x'; S = 'x'; C = 'x' } }
        $e | Should -Not -BeOfType ([System.Security.SecurityException])
        $e.Message | Should -BeLike '*Windows*'
    }
}

Describe 'Assert-ProductInfo' -Skip:(-not $IsWindows) {
    It 'rejects a wrong product version' {
        $name = (Get-Item $script:signed).VersionInfo.ProductName.Trim()
        $e = Get-ThrownException { Assert-ProductInfo -Path $script:signed -Version '0.0.0' -ProductName $name }
        $e | Should -BeOfType ([System.Security.SecurityException])
        $e.Message | Should -BeLike '*0.0.0*'
    }

    It 'rejects a wrong product name' {
        $version = (Get-Item $script:signed).VersionInfo.ProductVersion.Trim()
        $e = Get-ThrownException { Assert-ProductInfo -Path $script:signed -Version $version -ProductName 'Typeless' }
        $e | Should -BeOfType ([System.Security.SecurityException])
        $e.Message | Should -BeLike '*Typeless*'
    }
}

Describe 'Save-UpstreamFile' {
    It 'gets past a broken copy that a cache keeps serving' {
        # A cache keyed by the URL: the original URL keeps answering with the
        # truncated body, any other URL reaches the origin.
        Mock -ModuleName UpstreamVerification Start-Sleep {}
        Mock -ModuleName UpstreamVerification Invoke-WebRequest {
            $body = if ($Uri -ceq 'https://example.test/setup.exe') { 'trunc' } else { 'genuine installer' }
            Set-Content -LiteralPath $OutFile -Value $body -NoNewline
        }
        $genuine = Join-Path $TestDrive 'genuine.exe'
        Set-Content -LiteralPath $genuine -Value 'genuine installer' -NoNewline
        $expected = (Get-FileHash -LiteralPath $genuine -Algorithm SHA256).Hash

        $path = Save-UpstreamFile -Uri 'https://example.test/setup.exe' -What 'setup' -ExpectedHash $expected
        (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash | Should -Be $expected
        Remove-Item -LiteralPath $path
    }

    It 'does not call a hash that never matches a verdict' {
        # A cache that ignores the query keeps the broken copy for every attempt;
        # the delivery is at fault, not the file upstream names.
        Mock -ModuleName UpstreamVerification Start-Sleep {}
        Mock -ModuleName UpstreamVerification Invoke-WebRequest {
            Set-Content -LiteralPath $OutFile -Value 'trunc' -NoNewline
        }
        $e = Get-ThrownException { Save-UpstreamFile -Uri 'https://example.test/setup.exe' -What 'setup' -ExpectedHash ('a' * 64) }
        $e | Should -Not -BeOfType ([System.Security.SecurityException])
        $e.Message | Should -BeLike '*upstream names*'
    }
}

Describe 'Assert-DistinctHashes' {
    It 'rejects one file packaged as both architectures' {
        Get-ThrownException { Assert-DistinctHashes -Hash64 'aa' -HashArm64 'AA' } |
            Should -BeOfType ([System.Security.SecurityException])
    }

    It 'accepts different files' {
        { Assert-DistinctHashes -Hash64 'aa' -HashArm64 'bb' } | Should -Not -Throw
    }
}

Describe 'Assert-GitHubAttestation' {
    BeforeAll {
        $script:hash    = 'a' * 64
        $script:asset   = 'mise-v1.0.0-windows-x64.zip'
        $script:binDir  = Join-Path $TestDrive 'bin'
        New-Item -ItemType Directory -Path $script:binDir | Out-Null

        # A stand-in for gh: 'api' prints $env:STUB_API_STDERR to stderr and
        # $env:STUB_API_FILE to stdout, anything else prints $env:STUB_VERIFY_FILE
        # and exits with $env:STUB_VERIFY_RC.
        if ($IsWindows) {
            Set-Content -Path (Join-Path $script:binDir 'gh.cmd') -Value @(
                '@echo off'
                'if not "%1"=="api" goto verify'
                'if defined STUB_API_STDERR echo %STUB_API_STDERR% 1>&2'
                'type "%STUB_API_FILE%"'
                'exit /b %STUB_API_RC%'
                ':verify'
                'type "%STUB_VERIFY_FILE%"'
                'exit /b %STUB_VERIFY_RC%'
            )
        } else {
            $stub = Join-Path $script:binDir 'gh'
            Set-Content -Path $stub -Value @(
                '#!/bin/sh'
                'if [ "$1" = "api" ]; then [ -n "$STUB_API_STDERR" ] && echo "$STUB_API_STDERR" >&2; cat "$STUB_API_FILE"; exit "$STUB_API_RC"; fi'
                'cat "$STUB_VERIFY_FILE"'
                'exit "$STUB_VERIFY_RC"'
            )
            chmod +x $stub
        }

        function Set-Stub([string] $VerifyOutput, [int] $ExitCode = 0, [string] $ApiOutput = 'ahead', [int] $ApiExitCode = 0) {
            $env:STUB_VERIFY_FILE = Join-Path $TestDrive 'verify.out'
            $env:STUB_API_FILE    = Join-Path $TestDrive 'api.out'
            $env:STUB_VERIFY_RC   = "$ExitCode"
            $env:STUB_API_RC      = "$ApiExitCode"
            Set-Content -Path $env:STUB_VERIFY_FILE -Value $VerifyOutput
            Set-Content -Path $env:STUB_API_FILE    -Value $ApiOutput
        }

        # The fields as gh 2.107.0 prints them for a mise release.
        function New-AttestationJson(
            [string] $Trigger     = 'push',
            [string] $SubjectName = "./$script:asset",
            [string] $SignerUri   = 'https://github.com/jdx/mise/.github/workflows/release.yml@refs/tags/v1.0.0',
            [string] $SourceRef   = 'refs/tags/v1.0.0',
            [string] $Runner      = 'github-hosted'
        ) {
            @(@{ verificationResult = @{
                signature = @{ certificate = @{
                    issuer                 = 'https://token.actions.githubusercontent.com'
                    buildSignerURI         = $SignerUri
                    sourceRepositoryURI    = 'https://github.com/jdx/mise'
                    sourceRepositoryRef    = $SourceRef
                    sourceRepositoryDigest = 'f' * 40
                    runnerEnvironment      = $Runner
                    buildTrigger           = $Trigger
                } }
                statement = @{ subject = @(
                    @{ name = './mise-v1.0.0-linux-x64'; digest = @{ sha256 = 'b' * 64 } }
                    @{ name = $SubjectName; digest = @{ sha256 = $script:hash } }
                ) }
            } }) | ConvertTo-Json -Depth 10 -AsArray
        }

        function Invoke-Check {
            Assert-GitHubAttestation -Path (Join-Path $TestDrive 'any.zip') -Sha256 $script:hash `
                -AssetName $script:asset -Repo 'jdx/mise' `
                -SignerWorkflow 'jdx/mise/.github/workflows/release.yml' `
                -SourceRef 'refs/tags/v1.0.0' -Branch 'main'
        }
    }

    BeforeEach {
        $script:savedPath = $env:PATH
        $env:PATH = $script:binDir + [IO.Path]::PathSeparator + $env:PATH
    }

    AfterEach {
        $env:PATH = $script:savedPath
        Remove-Item Env:STUB_VERIFY_FILE, Env:STUB_API_FILE, Env:STUB_VERIFY_RC, Env:STUB_API_RC, Env:STUB_API_STDERR -ErrorAction SilentlyContinue
    }

    It 'passes when the trigger, the subject and the commit all match' {
        Set-Stub -VerifyOutput (New-AttestationJson)
        { Invoke-Check } | Should -Not -Throw
    }

    # What gh 2.107.0 prints: no attestation yet (or a token that cannot read
    # them), an attestation from another signer, and any other failure.
    It 'treats gh failing to verify as an error, not a verdict: <Output>' -TestCases @(
        @{ Output = 'Error: HTTP 404: Not Found (https://api.github.com/repos/jdx/mise/attestations/sha256:aa?per_page=30)' }
        @{ Output = 'Error: verifying with issuer "sigstore.dev"' }
        @{ Output = 'Error: HTTP 502: Bad Gateway' }
    ) {
        Set-Stub -VerifyOutput $Output -ExitCode 1
        $e = Get-ThrownException { Invoke-Check }
        $e | Should -Not -BeOfType ([System.Security.SecurityException])
        $e.Message | Should -BeLike "*$($Output.Substring(7, 12))*"
    }

    It 'rejects an attestation from <Case>' -TestCases @(
        @{ Case = 'another workflow'; Json = { New-AttestationJson -SignerUri 'https://github.com/jdx/mise/.github/workflows/test.yml@refs/tags/v1.0.0' } }
        @{ Case = 'another tag';      Json = { New-AttestationJson -SignerUri 'https://github.com/jdx/mise/.github/workflows/release.yml@refs/tags/v0.9.0' -SourceRef 'refs/tags/v0.9.0' } }
        @{ Case = 'a self-hosted runner'; Json = { New-AttestationJson -Runner 'self-hosted' } }
        @{ Case = 'a workflow dispatch';  Json = { New-AttestationJson -Trigger 'workflow_dispatch' } }
        @{ Case = 'another asset name';   Json = { New-AttestationJson -SubjectName './mise-v1.0.0-windows-arm64.zip' } }
    ) {
        # Each case changes one field of the attestation the first test accepts.
        Set-Stub -VerifyOutput (& $Json)
        Get-ThrownException { Invoke-Check } | Should -BeOfType ([System.Security.SecurityException])
    }

    It 'rejects a commit that main does not contain' {
        Set-Stub -VerifyOutput (New-AttestationJson) -ApiOutput 'diverged'
        $e = Get-ThrownException { Invoke-Check }
        $e | Should -BeOfType ([System.Security.SecurityException])
        $e.Message | Should -BeLike '*main*'
    }

    It 'reads the comparison from stdout when gh also writes to stderr' {
        Set-Stub -VerifyOutput (New-AttestationJson)
        $env:STUB_API_STDERR = 'A new release of gh is available'
        { Invoke-Check } | Should -Not -Throw
    }

    It 'does not call JSON without the fields it checks a verdict' {
        # What a change in gh's output format would look like: a verified result
        # whose certificate summary and subjects are not where they were.
        Set-Stub -VerifyOutput '[{"verificationResult":{"signature":{"certificate":{}},"statement":{"subject":[]}}}]'
        $e = Get-ThrownException { Invoke-Check }
        $e | Should -Not -BeOfType ([System.Security.SecurityException])
        $e.Message | Should -BeLike '*gh*'
    }

    It 'reports why the commit could not be compared, not as a verdict' {
        Set-Stub -VerifyOutput (New-AttestationJson) -ApiOutput 'gh: Not Found (HTTP 404)' -ApiExitCode 1
        $e = Get-ThrownException { Invoke-Check }
        $e | Should -Not -BeOfType ([System.Security.SecurityException])
        $e.Message | Should -BeLike '*HTTP 404*'
    }

    It 'throws, not as a verdict, when gh is missing' {
        $env:PATH = Join-Path $TestDrive 'empty'
        $e = Get-ThrownException { Invoke-Check }
        $e | Should -Not -BeOfType ([System.Security.SecurityException])
        $e.Message | Should -BeLike '*gh was not found*'
    }
}

Describe 'Failure records' {
    BeforeEach {
        $script:saved = @{
            List    = $env:UPSTREAM_CHECK_FAILURES
            Dir     = $env:UPSTREAM_CHECK_FAILURES_DIR
            Actions = $env:GITHUB_ACTIONS
        }
        $env:UPSTREAM_CHECK_FAILURES_DIR = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        Remove-Item Env:GITHUB_ACTIONS -ErrorAction SilentlyContinue

        # The workflow passes the records on as one 'records:'-prefixed string.
        function Set-RecordList {
            $entries = Get-ChildItem -Path $env:UPSTREAM_CHECK_FAILURES_DIR -File -ErrorAction SilentlyContinue |
                ForEach-Object { "$($_.Name)=$((Get-Content -Raw $_.FullName).Trim())" }
            $env:UPSTREAM_CHECK_FAILURES = 'records:' + ($entries -join ';')
        }
    }

    AfterEach {
        $env:UPSTREAM_CHECK_FAILURES     = $script:saved.List
        $env:UPSTREAM_CHECK_FAILURES_DIR = $script:saved.Dir
        $env:GITHUB_ACTIONS              = $script:saved.Actions
    }

    It 'stops both architectures when one has a record' {
        Write-VerificationFailure -PackageId 'typeless' -Version '2.17.0' -Arch 'x64' -UpstreamHash ('c' * 128) -Message 'bad signer'
        Set-RecordList
        $e = Get-ThrownException { Assert-NoRecordedFailure -PackageId 'typeless' -Version '2.17.0' -Checks @(
            @{ Arch = 'arm64'; UpstreamHash = 'd' * 128 }
            @{ Arch = 'x64';   UpstreamHash = 'c' * 128 }
        ) }
        $e | Should -BeOfType ([System.Security.SecurityException])
        $e.Message | Should -BeLike '*bad signer*recorded failure*'
    }

    It 'does not stop another version' {
        Write-VerificationFailure -PackageId 'typeless' -Version '2.17.0' -Arch 'x64' -UpstreamHash ('c' * 128) -Message 'bad signer'
        Set-RecordList
        { Assert-NoRecordedFailure -PackageId 'typeless' -Version '2.17.1' -Checks @(
            @{ Arch = 'x64'; UpstreamHash = 'c' * 128 }) } | Should -Not -Throw
    }

    It 'does not stop a corrected file' {
        Write-VerificationFailure -PackageId 'typeless' -Version '2.17.0' -Arch 'x64' -UpstreamHash ('c' * 128) -Message 'bad signer'
        Set-RecordList
        { Assert-NoRecordedFailure -PackageId 'typeless' -Version '2.17.0' -Checks @(
            @{ Arch = 'x64'; UpstreamHash = 'e' * 128 }) } | Should -Not -Throw
    }

    It 'does nothing with an empty list' {
        $env:UPSTREAM_CHECK_FAILURES = 'records:'
        { Assert-NoRecordedFailure -PackageId 'mise' -Version '1.0.0' -Checks @(
            @{ Arch = 'x64'; UpstreamHash = 'a' * 64 }) } | Should -Not -Throw
    }

    It 'refuses to run in CI without the list' {
        Remove-Item Env:UPSTREAM_CHECK_FAILURES -ErrorAction SilentlyContinue
        $env:GITHUB_ACTIONS = 'true'
        $e = Get-ThrownException { Assert-NoRecordedFailure -PackageId 'mise' -Version '1.0.0' -Checks @(
            @{ Arch = 'x64'; UpstreamHash = 'a' * 64 }) }
        $e | Should -Not -BeOfType ([System.Security.SecurityException])
        $e.Message | Should -BeLike '*UPSTREAM_CHECK_FAILURES*'
    }

    It 'builds a file-name-safe key from a URL' {
        Get-FailureRecordKey -PackageId 'mise' -Version '2026.12.9' -Arch 'arm64' -UpstreamHash 'https://example.test/a.zip' |
            Should -Match '^[a-z0-9.-]+_[0-9.]+_[a-z0-9]+_[0-9a-f]{16}\.txt$'
    }
}

Describe 'Invoke-InstallerVerification' {
    BeforeEach {
        $script:savedDir = $env:UPSTREAM_CHECK_FAILURES_DIR
        $env:UPSTREAM_CHECK_FAILURES_DIR = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:callArgs = @{
            PackageId = 'typeless'; Version = '2.17.0'; Arch = 'x64'
            Url = 'https://example.test/Typeless-2.17.0-x64-Setup.exe'
            ExpectedHash = 'c' * 128; Algorithm = 'SHA512'
            Subject = @{ CN = 'Simply LLC'; O = 'Simply LLC'; S = 'California'; C = 'US' }
            ProductName = 'Typeless'
        }
    }

    AfterEach { $env:UPSTREAM_CHECK_FAILURES_DIR = $script:savedDir }

    It 'records a verdict with its reason, without the temporary file name, and rethrows it' {
        $tempFile = Join-Path $TestDrive 'a1b2c3.exe'
        Set-Content -Path $tempFile -Value 'x'
        Mock -ModuleName UpstreamVerification Save-UpstreamFile { $tempFile }
        Mock -ModuleName UpstreamVerification Assert-AuthenticodeSigner {
            throw [System.Security.SecurityException]::new("$Path has Authenticode status NotSigned, expected Valid")
        }
        $callArgs = $script:callArgs
        Get-ThrownException { Invoke-InstallerVerification @callArgs } |
            Should -BeOfType ([System.Security.SecurityException])
        @(Get-ChildItem -Path $env:UPSTREAM_CHECK_FAILURES_DIR -File).Count | Should -Be 1
        $record = Get-Content -Raw (Get-ChildItem -Path $env:UPSTREAM_CHECK_FAILURES_DIR -File | Select-Object -First 1).FullName
        $record | Should -BeLike '*NotSigned*'
        $record | Should -Not -BeLike '*a1b2c3*'
    }

    It 'does not record a failed download' {
        Mock -ModuleName UpstreamVerification Save-UpstreamFile { throw [System.Net.WebException]::new('connection reset') }
        $callArgs = $script:callArgs
        Get-ThrownException { Invoke-InstallerVerification @callArgs } |
            Should -BeOfType ([System.Net.WebException])
        Test-Path $env:UPSTREAM_CHECK_FAILURES_DIR | Should -BeFalse
    }
}

Describe 'Invoke-AttestedDownloadVerification' {
    BeforeEach {
        $script:savedDir = $env:UPSTREAM_CHECK_FAILURES_DIR
        $env:UPSTREAM_CHECK_FAILURES_DIR = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:attestArgs = @{
            PackageId = 'mise'; Version = '1.0.0'; Arch = 'x64'
            Url = 'https://example.test/mise-v1.0.0-windows-x64.zip'; ExpectedHash = 'a' * 64
            AssetName = 'mise-v1.0.0-windows-x64.zip'; Repo = 'jdx/mise'
            SignerWorkflow = 'jdx/mise/.github/workflows/release.yml'; SourceRef = 'refs/tags/v1.0.0'; Branch = 'main'
        }
        $file = Join-Path $TestDrive 'download.zip'
        Set-Content -Path $file -Value 'x'
        Mock -ModuleName UpstreamVerification Save-UpstreamFile { $file }
    }

    AfterEach { $env:UPSTREAM_CHECK_FAILURES_DIR = $script:savedDir }

    It 'records a rejected attestation' {
        Mock -ModuleName UpstreamVerification Assert-GitHubAttestation { throw [System.Security.SecurityException]::new('no attestation built on a push') }
        $attestArgs = $script:attestArgs
        Get-ThrownException { Invoke-AttestedDownloadVerification @attestArgs } |
            Should -BeOfType ([System.Security.SecurityException])
        @(Get-ChildItem -Path $env:UPSTREAM_CHECK_FAILURES_DIR -File).Count | Should -Be 1
    }

    It 'does not record a gh error' {
        Mock -ModuleName UpstreamVerification Assert-GitHubAttestation { throw [System.InvalidOperationException]::new('HTTP 401: Bad credentials') }
        $attestArgs = $script:attestArgs
        Get-ThrownException { Invoke-AttestedDownloadVerification @attestArgs } |
            Should -BeOfType ([System.InvalidOperationException])
        Test-Path $env:UPSTREAM_CHECK_FAILURES_DIR | Should -BeFalse
    }
}
