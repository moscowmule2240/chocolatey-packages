$ErrorActionPreference = 'Stop'

# Per-architecture installers. Kept in sync by ../update.ps1 (AU).
# The checksums are the sha512 digests published in upstream's own electron-builder
# update feeds (latest.yml / arm64.yml) - the same ones the app's updater verifies.
$url64         = 'https://typeless-static.com/desktop-release/Typeless-2.17.0-x64-Setup.exe'
$checksum64    = '9d5f2729c73d9ce84a0671f67ebe48c8dfd5cf13d2986431296a23b979fa0c621e2c7ce877c9144a6d8bd77de56a56fdbd45737102be040325546c884065b818'
$urlArm64      = 'https://typeless-static.com/desktop-release/Typeless-2.17.0-arm64-Setup.exe'
$checksumArm64 = '4a30856b4a5e708835116256a2064c0df984b2fdcdc3e032398b2473aa520ff119bab69ddf633aad9bff3e235593f6e4ec64d594739c4f12ec10af5428183755'

# Detect ARM64 even when Chocolatey runs as an x64 (emulated) process on ARM hardware.
$isArm64 = ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') -or ($env:PROCESSOR_ARCHITEW6432 -eq 'ARM64')

$packageArgs = @{
  packageName    = $env:ChocolateyPackageName
  fileType       = 'exe'
  url            = if ($isArm64) { $urlArm64 }      else { $url64 }
  checksum       = if ($isArm64) { $checksumArm64 } else { $checksum64 }
  checksumType   = 'sha512'
  softwareName   = 'Typeless*'
  # NSIS (electron-builder) silent switch.
  silentArgs     = '/S'
  validExitCodes = @(0)
}

Install-ChocolateyPackage @packageArgs
