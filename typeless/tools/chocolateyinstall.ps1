$ErrorActionPreference = 'Stop'

# Per-architecture installers. Kept in sync by ../update.ps1 (AU).
# The checksums are the sha512 digests published in upstream's own electron-builder
# update feeds (latest.yml / arm64.yml) - the same ones the app's updater verifies.
$url64         = 'https://typeless-static.com/desktop-release/Typeless-2.16.0-x64-Setup.exe'
$checksum64    = 'd550d952a4499bec985e6e6aba88f2cf3ee39baae20ec9289f3be15873a443307035329a37742519b943a7083031f24860b8bff36a688409b808c4cbb8e997c4'
$urlArm64      = 'https://typeless-static.com/desktop-release/Typeless-2.16.0-arm64-Setup.exe'
$checksumArm64 = '3e88a754ae81f3de97f2585b55b45789deb038d0ebc273ac963593117f1909a1ede005c39c87631c9d15f57f493ed789a0144a8ddcc33e0bbb830ce1ab4120d4'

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
