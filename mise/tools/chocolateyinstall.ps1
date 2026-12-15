$ErrorActionPreference = 'Stop'
$toolsDir = Split-Path -Parent $MyInvocation.MyCommand.Definition

# Rewritten by ../update.ps1 on every release. The checksums come from the GitHub
# release assets' digest field, so they are the hashes GitHub itself records.
$url64         = 'https://github.com/jdx/mise/releases/download/v2026.12.9/mise-v2026.12.9-windows-x64.zip'
$checksum64    = '5d4c9f31c490fbee0cd7490927d3da95005c2783969faf6b55321c0c636340a6'
$urlArm64      = 'https://github.com/jdx/mise/releases/download/v2026.12.9/mise-v2026.12.9-windows-arm64.zip'
$checksumArm64 = 'bdda1ccc08a5be1498d99475e2755e3dd15d3ab873e38602dc93cc6859406107'

# Upstream ships x64 and arm64 archives only. Install-ChocolateyZipPackage takes a
# 32-bit and a 64-bit url, which cannot express arm64, so the archive is chosen
# here and handed over as a single url.
#
# --x86 is checked first: there is no 32-bit build to honour it with, and
# installing the x64 build instead would silently ignore the switch.
# arm64 is tested before x64 because Windows on ARM also reports
# Is64BitOperatingSystem = $true.
$isArm64 = ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') -or ($env:PROCESSOR_ARCHITEW6432 -eq 'ARM64')

if ($env:chocolateyForceX86) {
    throw 'mise publishes no 32-bit Windows build, so --x86 cannot be honoured.'
} elseif ($isArm64) {
    $url = $urlArm64; $checksum = $checksumArm64
} elseif ([Environment]::Is64BitOperatingSystem) {
    $url = $url64;    $checksum = $checksum64
} else {
    throw 'mise publishes no 32-bit Windows build; it needs 64-bit Windows (x64 or ARM64).'
}

# Both archives are 64-bit, so they go in the 64-bit parameters; that is what
# --download-checksum-x64 overrides. The 32-bit ones stay empty, since the
# checks above have already stopped every case that would use them.
Install-ChocolateyZipPackage `
    -PackageName    $env:ChocolateyPackageName `
    -Url64bit       $url `
    -Checksum64     $checksum `
    -ChecksumType64 'sha256' `
    -UnzipLocation  $toolsDir

# The archive always expands to mise\bin\ with mise.exe and mise-shim.exe side by
# side. mise looks for mise-shim.exe next to its own executable, so the pair is
# left where the archive puts it.
$prefix = Join-Path $toolsDir 'mise'
$binDir = Join-Path $prefix 'bin'
if (-not (Test-Path (Join-Path $binDir 'mise.exe')))      { throw "Could not find mise\bin\mise.exe under $toolsDir after unpacking." }
if (-not (Test-Path (Join-Path $binDir 'mise-shim.exe'))) { throw "Could not find mise\bin\mise-shim.exe under $toolsDir after unpacking." }

# Chocolatey shims every .exe in the package folder. mise-shim.exe is not a
# command: it is the template mise copies to build its own shims, and a launcher
# for it on PATH would serve no purpose. The .ignore file keeps it off PATH.
New-Item -ItemType File -Force -Path (Join-Path $binDir 'mise-shim.exe.ignore') | Out-Null

# mise looks for this marker under its install prefix, two levels above the
# executable (tools\mise). With it, mise self-update refuses to replace files that
# Chocolatey installed and tracks, and mise points users at their package manager.
$libDir = Join-Path $prefix 'lib'
New-Item -ItemType Directory -Force -Path $libDir | Out-Null
New-Item -ItemType File -Force -Path (Join-Path $libDir '.disable-self-update') | Out-Null

# Shims that mise built before this install are copies of the previous
# mise-shim.exe. They live in each user's own data directory, so each user
# rebuilds them; the script only says how.
Write-Host "If you used mise before this install, run 'mise reshim --force' to rebuild your mise shims from the new mise-shim.exe."
