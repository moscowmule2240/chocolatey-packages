$ErrorActionPreference = 'Stop'

# Per-architecture installers. Kept in sync by ../update.ps1 (AU).
# The checksums are the sha512 digests published in upstream's own electron-builder
# update feeds (latest.yml / arm64.yml) - the same ones the app's updater verifies.
$url64         = 'https://typeless-static.com/desktop-release/Typeless-2.18.0-x64-Setup.exe'
$checksum64    = 'b8b8532bce87d6e17319712ac777cc05893a19fea91de2e8e1f1c0ede5e647fc5c70d83f5e6a610b612c5e2f74bfd4ed99bab6af1d85b57140f7523a02d97b04'
$urlArm64      = 'https://typeless-static.com/desktop-release/Typeless-2.18.0-arm64-Setup.exe'
$checksumArm64 = '860f8729b54825135a8d09f89b537b285e6e67163f10e013de2ef833fbe4adbcb8aa988e3837b3e9e1d91219276ca183a9c95b4ffb80d413225bee8d491cce35'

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
