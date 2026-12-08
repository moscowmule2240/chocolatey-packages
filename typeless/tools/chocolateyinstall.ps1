$ErrorActionPreference = 'Stop'

# Per-architecture installers. Kept in sync by ../update.ps1 (AU).
# The checksums are the sha512 digests published in upstream's own electron-builder
# update feeds (latest.yml / arm64.yml) - the same ones the app's updater verifies.
$url64         = 'https://typeless-static.com/desktop-release/Typeless-2.15.0-x64-Setup.exe'
$checksum64    = 'f925536edb2e37674f7590b1c7d01683cd1359545544e18f16459134c094d1d0c138fc4e6fe8fd4d538c5c02d9843352028d56f6e381cd8a1a49ee097fc63d90'
$urlArm64      = 'https://typeless-static.com/desktop-release/Typeless-2.15.0-arm64-Setup.exe'
$checksumArm64 = 'f9740940b31baf749f06daa1a025567df0d5b712cf95b8724ca5375266ddfcf8b14501e6dddd9ac1c6ecab06216ca87c9bdad174938f5bbf27367ef7ee4f89da'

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
