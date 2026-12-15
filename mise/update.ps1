<#
  AU (Chocolatey Automatic Updater) script for the mise package.

  mise publishes GitHub releases, so the version, the two per-architecture
  archive URLs and their checksums all come from the releases API. Each asset
  carries a digest field ("sha256:<hex>"), so no archive is downloaded to be
  hashed - about 170 MB saved on every release across the two of them.

  Local use:
    Install-Module AU -Scope CurrentUser   # (or: Install-Module Chocolatey-AU)
    ./update.ps1
#>
Import-Module AU
Import-Module (Join-Path $PSScriptRoot '../scripts/ChocoUpdate.psm1')   -Force
Import-Module (Join-Path $PSScriptRoot '../scripts/GitHubRelease.psm1') -Force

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
    # Only reached on a real update. The checksums are normally already set from
    # the asset digests; this is the fallback for a release that publishes none,
    # and it is the only path that downloads the archives.
    foreach ($pair in @(
        @{ Url = 'URL64';    Checksum = 'Checksum64'    },
        @{ Url = 'URLArm64'; Checksum = 'ChecksumArm64' }
    )) {
        if (-not $Latest[$pair.Checksum]) {
            Write-Host "  $($pair.Url) asset carries no digest; hashing the download instead."
            $Latest[$pair.Checksum] = Get-RemoteChecksum $Latest[$pair.Url]
        }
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

# Checksums come from the release assets (see au_GetLatest), so disable AU's own
# checksum step - it would re-download the archives to recompute them.
# -NoReadme: AU otherwise overwrites the nuspec <description> with the package
# folder's README.md (minus its first 2 lines). The nuspec carries a
# hand-curated, user-facing <description>, so opt out of that behaviour.
Update-Package -ChecksumFor none -NoReadme
