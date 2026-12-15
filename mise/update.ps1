<#
  AU (Chocolatey Automatic Updater) script for the mise package.

  mise publishes GitHub releases, so the version, the two per-architecture
  archive URLs and their checksums all come from the releases API. The digest
  comes from the same release as the archive, so it proves nothing about who
  built it. When the release is newer than the nuspec, au_BeforeUpdate downloads
  both zips (about 170 MB) and packages them only if each has a GitHub
  attestation from upstream's release workflow at the release tag, built on a
  push of a commit that main contains, naming the file as the expected asset
  (scripts/UpstreamVerification.psm1). Runs with nothing new download nothing.

  A local run needs gh, signed in (gh auth login), to read the attestations.

  Local use:
    Install-Module AU -Scope CurrentUser   # (or: Install-Module Chocolatey-AU)
    ./update.ps1
#>
Import-Module AU
Import-Module (Join-Path $PSScriptRoot '../scripts/ChocoUpdate.psm1')   -Force
Import-Module (Join-Path $PSScriptRoot '../scripts/GitHubRelease.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '../scripts/UpstreamVerification.psm1') -Force

$ErrorActionPreference = 'Stop'

# AU resolves the .nuspec relative to the current directory.
Set-Location -Path $PSScriptRoot

$Repo = 'jdx/mise'

function global:au_GetLatest {
    $release = Get-GitHubLatestRelease -Repo $Repo
    $version = Get-ReleaseVersion -Release $release

    # Exact names only. The same release ships bare .exe files for the same
    # architectures, which lack mise-shim.exe, and a loose match could pick one.
    # Select-ReleaseAsset throws on anything other than exactly one match.
    $x64   = Select-ReleaseAsset -Release $release -Name "mise-v$version-windows-x64.zip"
    $arm64 = Select-ReleaseAsset -Release $release -Name "mise-v$version-windows-arm64.zip"

    return @{
        Version       = $version
        URL64         = $x64.browser_download_url
        Checksum64    = Get-AssetChecksum -Asset $x64      # $null if the digest is gone
        URLArm64      = $arm64.browser_download_url
        ChecksumArm64 = Get-AssetChecksum -Asset $arm64
    }
}

function global:au_BeforeUpdate {
    $version = $Latest.Version
    $files = @(
        @{ Arch = 'x64';   Url = $Latest.URL64;    Digest = $Latest.Checksum64;    Field = 'Checksum64'    }
        @{ Arch = 'arm64'; Url = $Latest.URLArm64; Digest = $Latest.ChecksumArm64; Field = 'ChecksumArm64' }
    )

    # Before the first download, so a version that already failed is not fetched
    # again for either architecture. Without a digest the URL stands in for it.
    Assert-NoRecordedFailure -PackageId 'mise' -Version $version -Checks @(
        $files | ForEach-Object { @{ Arch = $_.Arch; UpstreamHash = $(if ($_.Digest) { $_.Digest } else { $_.Url }) } }
    )

    foreach ($file in $files) {
        # The asset name is built from the version and architecture, not taken
        # from the URL, so the attestation has to name this file as exactly that.
        $Latest[$file.Field] = Invoke-AttestedDownloadVerification -PackageId 'mise' -Version $version -Arch $file.Arch `
            -Url $file.Url -ExpectedHash $file.Digest -AssetName "mise-v$version-windows-$($file.Arch).zip" `
            -Repo $Repo -SignerWorkflow 'jdx/mise/.github/workflows/release.yml' -SourceRef "refs/tags/v$version" -Branch 'main'
    }
}

# Written out rather than calling Get-DualArchSearchReplace. GitHubRelease.psm1
# imports ChocoUpdate.psm1 again with -Force from inside its own module scope,
# which removes the import made above, so ChocoUpdate's functions are not
# visible to this script once both modules are loaded.
function global:au_SearchReplace {
    @{
        'tools\chocolateyinstall.ps1' = @{
            "(?i)(\`$url64\s*=\s*)'[^']*'"         = "`${1}'$($Latest.URL64)'"
            "(?i)(\`$checksum64\s*=\s*)'[^']*'"    = "`${1}'$($Latest.Checksum64)'"
            "(?i)(\`$urlArm64\s*=\s*)'[^']*'"      = "`${1}'$($Latest.URLArm64)'"
            "(?i)(\`$checksumArm64\s*=\s*)'[^']*'" = "`${1}'$($Latest.ChecksumArm64)'"
        }
    }
}

# The checksums are the ones verified in au_BeforeUpdate, so disable AU's own
# checksum step - it would download the archives again.
# -NoReadme: AU otherwise overwrites the nuspec <description> with the package
# folder's README.md (minus its first 2 lines). The nuspec carries a
# hand-curated, user-facing <description>, so opt out of that behaviour.
Update-Package -ChecksumFor none -NoReadme
