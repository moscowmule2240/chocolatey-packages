# typeless

Community-maintained Chocolatey package for **Typeless** — an AI voice dictation app
that turns natural speech into finished, ready-to-send text inside any Windows
application. It downloads the official `Typeless-<version>-<arch>-Setup.exe` from the
vendor's servers at install time.

> **Account required.** Typeless needs an account to use. There is a free tier with a
> weekly word allowance; unlimited use is a paid subscription. This package installs
> the application only — it does not include or provide a subscription.
>
> This package is **not** affiliated with or endorsed by Typeless. "Typeless" is a
> trademark of its respective owner.

## nuspec metadata URLs

Of the optional `docsUrl`, `mailingListUrl`, `bugTrackerUrl` and `projectSourceUrl`,
only `docsUrl` applies here — Typeless is closed-source commercial software with no
public issue tracker or mailing list, so the other three have nothing legitimate to
point at and are deliberately omitted. (`https://www.typeless.com/contact` is a
contact form, not an issue tracker.)

The `trial` and `license` tags match the licensing disclosure in the description.

## Upstream layout

The download page (`/downloads`) has no direct links: its buttons call
`https://www.typeless.com/desktop/<platform>/download`, which redirects to the real
artifact on `typeless-static.com`. The app is built with **electron-builder**, which
also publishes an auto-update feed next to the installers:

| Resource | URL |
|---|---|
| Update feed — windows-x64 | `https://typeless-static.com/desktop-release/latest.yml` |
| Update feed — windows-arm64 | `https://typeless-static.com/desktop-release/arm64.yml` |
| Installer | `https://typeless-static.com/desktop-release/Typeless-<version>-<arch>-Setup.exe` |

Each feed carries the version, the exact artifact filename and its **sha512**, so
`update.ps1` reads both rather than scraping the marketing site. Nothing is guessed —
the filename comes from the feed's `path:` and must be exactly
`Typeless-<version>-<arch>-Setup.exe`, and the checksum is the feed's own digest
(base64 in the feed, converted to hex for Chocolatey). The feed comes from the same
place as the installers, so the package is built only after the checks in
"Signature check" below.

Two upstream quirks worth knowing about:

> - The arm64 feed is `arm64.yml`, **not** the `latest-arm64.yml` that
>   electron-builder uses by default (that URL 404s here).
> - Both feeds are served as `application/x-www-form-urlencoded` (`application/octet-stream`
>   since 2.9.0), not as text. PowerShell only gives `Invoke-WebRequest` a `[string]` `.Content` for text-ish content types, so
>   these responses arrive as `[byte[]]` and have to be UTF-8 decoded by hand — casting
>   with `[string]` silently yields `"112 100 100 ..."` (the decimal byte values joined by
>   spaces) instead of the document.

Releases are published one architecture at a time, so `update.ps1` refuses to build a
package when the two feeds report different versions — it skips that run and picks the
release up once both sides have landed.

The installer is **NSIS 3.04** (electron-builder's default Windows target), so the
silent switch is `/S` for both install and uninstall.

## Signature check

When the feeds name a newer version, `au_BeforeUpdate` downloads both installers
(about 400 MB together) and builds the package only if each one:

- hashes to the feed's `sha512` (a mismatch is retried with the cache bypassed, and
  is not recorded: it cannot be told apart from a broken delivery);
- carries a `Valid` Authenticode signature whose signer has exactly
  `CN=Simply LLC`, `O=Simply LLC`, `S=California`, `C=US`;
- has `ProductVersion` equal to the new version and `ProductName` equal to
  `Typeless` in its version resource.

The feed must also name different files for the two architectures; this is
checked before downloading and not recorded. `L`, the serial and the issuing CA are not
pinned, so a certificate renewal or an office move does not stop the updates while
the legal entity stays the same. The installers do not name their architecture in
anything signed (both are 32-bit NSIS stubs), so the architecture rests on the
feed's file names.

The check runs only on Windows; elsewhere `update.ps1` stops instead of skipping it.
The helpers are in `scripts/UpstreamVerification.psm1`.

A rejected file is recorded, and later runs fail at once without downloading the
same version again. A failed download or a hash mismatch is not recorded. Each saved entry carries the
records known so far for its version, so to clear a record after the cause is fixed, delete all of
the package's entries (not `gh cache delete --all`, which also drops the AU
module cache):

```bash
gh cache list --key upstream-check-failures-typeless-run- --json id --jq '.[].id' |
  xargs -n 1 gh cache delete
```

## Install behaviour — this is a per-user install

Verified on Windows with 2.1.0: the installer is electron-builder's one-click
**per-user** NSIS build. It does not ask for elevation and it installs into the
profile of whoever runs it:

| | |
|---|---|
| Install location | `%LOCALAPPDATA%\Programs\Typeless` |
| Uninstall entry | **HKCU**`\Software\Microsoft\Windows\CurrentVersion\Uninstall\<guid>` |
| `UninstallString` | `"…\Uninstall Typeless.exe" /currentuser` |

Two consequences worth knowing:

- **It lands in the calling user's profile, not machine-wide.** Elevation does not
  change that (an elevated prompt is still the same user), so an interactive
  `choco install` behaves as expected. But running Chocolatey as **SYSTEM** or as a
  separate admin account — unattended deployment, some CI/MDM setups — installs it
  into *that* account's profile, where the intended user will not see it.
- **The `UninstallString` carries a `/currentuser` argument.** `chocolateyuninstall.ps1`
  therefore splits the quoted executable from its arguments instead of just stripping
  quotes; folding the argument into the path yields a file name that does not exist.

## Updating to a new upstream version

**Automated.** The [`update-typeless.yml`](../.github/workflows/update-typeless.yml)
workflow runs `update.ps1` on a schedule and, on a new release, bumps the
`url`/`checksum`/`<version>` and repacks automatically — see the repo-level
[Automation section](../README.md#automation-auto-update-on-a-schedule).

**Architectures:** one nupkg covers both **windows-x64** and **windows-arm64** —
`chocolateyinstall.ps1` picks the right build at install time (ARM64 is detected via
`PROCESSOR_ARCHITECTURE` / `PROCESSOR_ARCHITEW6432`, so it works even when Chocolatey
runs as an emulated x64 process on ARM hardware).

### Manual update / local test

```powershell
Install-Module AU -Scope CurrentUser   # one-time
cd typeless
./update.ps1                            # detect latest, rewrite url/checksum, repack
```

`update.ps1` runs the signature check, so it needs Windows.

Or fully by hand: read the new version, filename and base64 `sha512` out of
`latest.yml` / `arm64.yml`, convert each digest to hex, and edit
`tools/chocolateyinstall.ps1` (URLs + checksums) and `<version>` in `typeless.nuspec`.
This skips the signature check, so run `Get-AuthenticodeSignature` on both
installers and compare the signer and version resource with "Signature check"
before publishing.

```bash
# base64 sha512 from the feed -> the hex form Chocolatey expects
curl -s https://typeless-static.com/desktop-release/latest.yml
python3 -c "import base64,sys; print(base64.b64decode(sys.argv[1]).hex())" '<base64>'
```
