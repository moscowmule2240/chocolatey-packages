<#
  AU (Chocolatey Automatic Updater) script for the typeless package.

  Typeless ships its Windows desktop app with electron-builder, which publishes an
  auto-update feed next to the installers - one per architecture:

    .../desktop-release/latest.yml   -> windows-x64
    .../desktop-release/arm64.yml    -> windows-arm64

  Each feed carries the version, the exact artifact filename and its sha512, so both
  are read instead of scraping the marketing site (whose download buttons only call
  /desktop/<platform>/download, a redirect resolved client-side).

  Taking the filename and hash straight from the feed means no artifact name is
  guessed. The feed and the installers come from the same place, though, so its
  hash proves nothing about who built them. When the feed names a newer version,
  au_BeforeUpdate downloads both installers and packages them only if each one
  matches the feed's hash, carries a valid Authenticode signature from the pinned
  signer, and names this version and product in its version resource
  (scripts/UpstreamVerification.psm1). That is the only time the ~400 MB are
  downloaded; runs with nothing new download nothing.

  Keeps BOTH the windows-x64 and windows-arm64 url/checksum in sync (the package
  picks the right one at install time), plus the nuspec <version>.

  Local use:
    Install-Module AU -Scope CurrentUser   # (or: Install-Module Chocolatey-AU)
    ./update.ps1

  In CI this is invoked from the repo root by
  .github/workflows/update-typeless.yml.
#>
Import-Module AU
Import-Module (Join-Path $PSScriptRoot '../scripts/ChocoUpdate.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '../scripts/UpstreamVerification.psm1') -Force

$ErrorActionPreference = 'Stop'

# AU resolves the .nuspec relative to the current directory.
Set-Location -Path $PSScriptRoot

$ReleaseBase = 'https://typeless-static.com/desktop-release'

<#
  Reads one electron-builder feed and returns @{ Version; File; Checksum }.

  The feed repeats the artifact's hash: once nested under files: and once at the
  top level. The patterns below anchor to column 0 so they only ever pick up the
  top-level (canonical) entries, e.g.

    version: 2.9.0
    files:
      - url: Typeless-2.9.0-x64-Setup.exe
        sha512: 5gEl3nOdgUKH...
    path: Typeless-2.9.0-x64-Setup.exe
    sha512: 5gEl3nOdgUKH...

  The sha512 value is written on one line (2.9.0 onwards) or as a folded scalar,
  "sha512: >-" with the digest on the next line (up to 2.8.x). Both are accepted.

  The feeds are served with a non-text content type (see README.md, "upstream
  quirks"); Get-ValidatedContent decodes the body as UTF-8 before the validator
  sees it.
#>
function global:Get-ReleaseFeed {
    param(
        [Parameter(Mandatory)][string] $Name,
        [Parameter(Mandatory)][string] $Arch
    )

    return Get-ValidatedContent -Uri "$ReleaseBase/$Name" -What "the $Arch release info in $Name" -Validate {
        param($yml)
        # [ \t] rather than \s: \s would cross the line break when a value is empty.
        $version = [regex]::Match($yml, '(?m)^version:[ \t]*(\d+\.\d+\.\d+)[ \t]*\r?$')
        $file    = [regex]::Match($yml, '(?m)^path:[ \t]*(\S+)[ \t]*\r?$')
        # Inline or folded ("sha512: >-", digest on the next line). Only base64
        # characters are captured, so the ">-" marker is never taken as the digest.
        $sha     = [regex]::Match($yml, '(?m)^sha512:[ \t]*(?:>-[ \t]*\r?\n[ \t]*)?([A-Za-z0-9+/]+={0,2})[ \t]*\r?$')
        if (-not ($version.Success -and $file.Success -and $sha.Success)) { return $null }

        # The feed publishes sha512 base64-encoded; Chocolatey wants it as hex.
        # Invalid base64 or anything but 64 bytes is not a SHA-512 (a truncated or
        # wrapped digest); treat it as not found so the feed is fetched again and,
        # if it stays that way, the run fails.
        try { $bytes = [System.Convert]::FromBase64String($sha.Groups[1].Value) } catch { return $null }
        if ($bytes.Length -ne 64) { return $null }
        @{
            Version  = $version.Groups[1].Value
            File     = $file.Groups[1].Value
            Checksum = [System.BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant()
        }
    }
}

function global:au_GetLatest {
    $x64 = Get-ReleaseFeed -Name 'latest.yml' -Arch 'windows-x64'
    $arm = Get-ReleaseFeed -Name 'arm64.yml'  -Arch 'windows-arm64'

    # A release is published one architecture at a time. If the two feeds disagree
    # the run caught it mid-publish - skip this run rather than shipping a package whose
    # two architectures are different versions.
    if ($x64.Version -ne $arm.Version) {
        throw "Architecture feeds disagree: latest.yml is $($x64.Version) but arm64.yml is $($arm.Version). Likely a partially-published release; will retry on the next run."
    }

    # The installers do not name their architecture in anything signed (every one is
    # a 32-bit PE file), so the file names are what ties each feed to its
    # architecture. They are also written into the install script, so nothing but
    # the exact expected name is accepted.
    foreach ($pair in @(@{ Feed = $x64; Arch = 'x64' }, @{ Feed = $arm; Arch = 'arm64' })) {
        $expected = "Typeless-$($pair.Feed.Version)-$($pair.Arch)-Setup.exe"
        if (-not ($pair.Feed.File -ceq $expected)) {
            throw "The $($pair.Arch) feed names '$($pair.Feed.File)', expected '$expected'."
        }
    }

    return @{
        Version       = $x64.Version
        URL64         = "$ReleaseBase/$($x64.File)"
        Checksum64    = $x64.Checksum
        URLArm64      = "$ReleaseBase/$($arm.File)"
        ChecksumArm64 = $arm.Checksum
    }
}

function global:au_BeforeUpdate {
    $packageId   = 'typeless'
    $subject     = @{ CN = 'Simply LLC'; O = 'Simply LLC'; S = 'California'; C = 'US' }
    $productName = 'Typeless'

    # Before the first download, so a version that already failed is not fetched
    # again for either architecture.
    Assert-NoRecordedFailure -PackageId $packageId -Version $Latest.Version -Checks @(
        @{ Arch = 'x64';   UpstreamHash = $Latest.Checksum64 }
        @{ Arch = 'arm64'; UpstreamHash = $Latest.ChecksumArm64 }
    )

    # Each download has to match the hash the feed names for it, so equal hashes
    # in the feed are the only way one file ends up packaged as both. Checked
    # before downloading and not recorded: once upstream fixes one side, the
    # other side's record would block the corrected version.
    Assert-DistinctHashes -Hash64 $Latest.Checksum64 -HashArm64 $Latest.ChecksumArm64

    $Latest.Checksum64 = Invoke-InstallerVerification -PackageId $packageId -Version $Latest.Version -Arch 'x64' `
        -Url $Latest.URL64 -ExpectedHash $Latest.Checksum64 -Algorithm SHA512 -Subject $subject -ProductName $productName
    $Latest.ChecksumArm64 = Invoke-InstallerVerification -PackageId $packageId -Version $Latest.Version -Arch 'arm64' `
        -Url $Latest.URLArm64 -ExpectedHash $Latest.ChecksumArm64 -Algorithm SHA512 -Subject $subject -ProductName $productName
}

function global:au_SearchReplace {
    Get-DualArchSearchReplace -Latest $Latest
}

# The checksums are the feed's, confirmed against the downloads in au_BeforeUpdate,
# so disable AU's own checksum step - it would download both installers again.
# -NoReadme: AU otherwise overwrites the nuspec <description> with the package
# folder's README.md (minus its first 2 lines). The nuspec carries a hand-curated,
# user-facing <description>, so opt out of that behaviour.
Update-Package -ChecksumFor none -NoReadme
