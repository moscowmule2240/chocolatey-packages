$ErrorActionPreference = 'Stop'

# Per-architecture installers. Kept in sync by ../update.ps1 (AU).
# The checksums are the sha512 digests published in upstream's own electron-builder
# update feeds (latest.yml / arm64.yml) - the same ones the app's updater verifies.
$url64         = 'https://typeless-static.com/desktop-release/Typeless-2.14.0-x64-Setup.exe'
$checksum64    = '2c9694fe1abf41246207e2e381dcca5a604c0b8b41795d48d346dd03a0a313b50f21107c9e8042f5704483bd418446ed9e98596d203b9ff65b7c232cf16fabc7'
$urlArm64      = 'https://typeless-static.com/desktop-release/Typeless-2.14.0-arm64-Setup.exe'
$checksumArm64 = '94516035b5106a6324eeecd3520a28ba3f5f7243db0fa901ba6b7e33bc6947278487fa76144f62de853fa5b2ba7de6ee9296aa7bf3f95edf82f88ede7769ad42'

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
