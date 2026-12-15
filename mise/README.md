# mise

[mise](https://mise.jdx.dev) — a polyglot manager for dev tools, environment
variables and tasks.

## Upstream

Releases: <https://github.com/jdx/mise/releases>

The package installs the official per-architecture archive,
`mise-v<version>-windows-x64.zip` or `mise-v<version>-windows-arm64.zip`. Note
the `v` inside the asset name; the tag is `v<version>` as well, and
`Get-ReleaseVersion` strips it for the package version.

The same release also carries bare `mise-v<version>-windows-<arch>.exe` files.
They are not used: they lack `mise-shim.exe`, and they are about three times
the size of the zip (289 MB against 91 MB for x64 in 2026.12.9). `update.ps1`
matches the zip names exactly so that a loose match cannot pick one of them.

The archive expands to:

```
mise/
├── bin/
│   ├── mise.exe
│   └── mise-shim.exe
├── LICENSE
└── README.md
```

## Signature check

The release's `digest` comes from the same place as the zip, so it proves nothing
about who built it. When the release is newer than the nuspec, `au_BeforeUpdate`
downloads both zips (about 170 MB) and builds the package only if each zip:

- hashes to the asset's `digest` (a mismatch is retried with the cache bypassed,
  and is not recorded: it cannot be told apart from a broken delivery);
- has a GitHub attestation that `gh attestation verify --repo jdx/mise` accepts;
- and, in that attestation, comes from
  `jdx/mise/.github/workflows/release.yml` at `refs/tags/v<version>` on a
  GitHub-hosted runner, was built on a `push`, is named
  `mise-v<version>-windows-<arch>.zip` for its own digest, and comes from a commit
  that `main` of `jdx/mise` contains.

gh's own policy flags are not used: its messages do not tell a missing attestation
from another signer or a network error, so the policy is read from its JSON. Only a
genuine attestation that breaks the policy is recorded; when gh cannot verify at
all (no attestation yet, an outage), the run fails without a record and the next
run checks again.

The last three close paths a stolen release token would otherwise have:
`release.yml` also runs on `workflow_dispatch` with `finish_draft_tag` and then
attests whatever bytes sit in the draft release; one provenance covers every asset
of a release, so only the subject name ties a file to its architecture; and a tag
on a commit pushed elsewhere builds and attests just as well. Anyone who can merge
to `main` upstream can still produce a genuine attestation.

A release that upstream finishes through the `finish_draft_tag` dispatch carries
only a `workflow_dispatch` attestation, so the check rejects it and the package
waits for the next release built on a tag push. That is the price of closing the
draft path.

minisign and GPG signatures are not used: the minisign key is written to a file in
the same release workflow, so it guards against less than the attestation and stays
usable once copied out.

A local run needs `gh` signed in (`gh auth login`). The helpers are in
`scripts/UpstreamVerification.psm1`. A rejected file is recorded, and later runs
fail at once without downloading the same version again; a failed download or a
hash mismatch is not recorded. Each saved entry carries the records known so far for its version, so to clear a record after
the cause is fixed, delete all of the package's entries (not
`gh cache delete --all`, which also drops the AU module cache):

```bash
gh cache list --key upstream-check-failures-mise-run- --json id --jq '.[].id' |
  xargs -n 1 gh cache delete
```

## Architectures

Two: `x64` and `arm64`. Upstream publishes no 32-bit Windows build.

`Install-ChocolateyZipPackage` accepts one 32-bit and one 64-bit URL and cannot
express arm64, so the install script selects the archive itself:

- **`--x86` and a 32-bit system both stop the install** with a message. There is
  no 32-bit build to honour `--x86` with, and handing over the x64 build would
  ignore the switch without saying so.
- **arm64 is tested before x64.** Windows on ARM also reports
  `Is64BitOperatingSystem = $true`, so the reverse order hands it the x64 build.

## Shims

mise needs `mise-shim.exe` next to `mise.exe`. In `windows_shim_mode = "exe"`,
the default since 2026.2.7, every shim mise creates in its shims directory is a
copy of that file, and `mise doctor` and `mise reshim` check it against the
running `mise.exe`. The package keeps the archive's `mise\bin\` layout as it is.

Chocolatey shims every `.exe` in the package folder by itself. `mise.exe` should
get one; `mise-shim.exe` should not, since it is a template, not a command. The
install script writes `mise-shim.exe.ignore` beside it, so `mise` is the only
command the package puts on `PATH`. Both the automatic shim and the `.ignore`
file go with the package folder on uninstall, so there is no uninstall script.

After an upgrade, shims that mise built earlier are still copies of the previous
`mise-shim.exe`. `mise reshim --force` rebuilds them; the nuspec description
says so, and the install script prints it at the end of every install. The
script does not run it: shims live in each user's
own data directory, which a machine-wide install run by an administrator should
not write to.

## Self-update

`mise self-update` would replace `mise.exe` inside the package folder, behind
Chocolatey's back. mise's [packaging guide](https://mise.jdx.dev/packaging.html)
asks packagers to turn it off. mise finds its install prefix two levels above
its own executable (`tools\mise`) and turns self-update off when
`lib\.disable-self-update` exists under it. The install script creates that
file after unpacking, as it does the `.ignore` file, so everything under
`tools\mise\` comes from the archive or from the script.

The guide also offers an instructions file, which would print the upgrade
command. It is not used: the command text would put `choco upgrade` under
`tools/`, which CPMR0010 rejects. Without it, `mise self-update` fails with
`mise is installed via a package manager, cannot update`. `mise self-update --force`
still goes past the marker, by design.

## Runtime

The package declares no `vcredist140` dependency. The C runtime is linked
statically: in 2026.12.9, the import tables of `mise.exe` and `mise-shim.exe`
(read from the PE headers; there are no delay imports) list only system DLLs
such as `KERNEL32.dll`, `ntdll.dll` and `advapi32.dll`, and no
`vcruntime140.dll`, `msvcp140.dll` or `api-ms-win-crt-*.dll`. A plain string
search finds `api-ms-win-crt-*` names inside `mise.exe`, but they are data in
the binary, not imports.

## Verified on Windows, 2026-12-16

Against 2026.12.9 on x64 Windows (Chocolatey 2.8.0,
`chocolatey-community-validation.extension` 0.2.0):

| Case | Result |
| --- | --- |
| `choco pack` | produces `mise.2026.12.9.nupkg` with no `CPMR` errors |
| x64 install (`choco install mise -s . -y --force`) | downloads `mise-v2026.12.9-windows-x64.zip` (checksum verified) and unpacks `bin\mise.exe`, `bin\mise-shim.exe`, `bin\mise-shim.exe.ignore`, and `lib\.disable-self-update` under `tools\mise` |
| Chocolatey shims | only `mise.exe` in `%ChocolateyInstall%\bin`; no shim for `mise-shim.exe`; `mise --version` reports `2026.12.9 windows-x64 (2026-12-15)` |
| mise shims (`windows_shim_mode = "exe"`) | `mise settings get windows_shim_mode` returns `exe`; after `mise reshim --force`, `%LOCALAPPDATA%\mise\shims\jq.exe` matches `tools\mise\bin\mise-shim.exe` by SHA-256 and runs `jq --version` (`jq-1.8.2`) |
| `mise doctor` | reports `self_update_available: no`, no stale `mise-shim.exe` warning, and `No problems found` |
| `mise self-update` | exits non-zero with `mise ERROR mise is installed via a package manager, cannot update` |
| `--x86` on x64 (`choco install mise -s . -y --force --x86`) | exits `-1` with `ERROR: mise publishes no 32-bit Windows build, so --x86 cannot be honoured.`; an already-installed 2026.12.9 remains usable (`mise --version` still reports `2026.12.9 windows-x64`) |
| Clean `choco uninstall mise -y` | removes `%ChocolateyInstall%\bin\mise.exe` and the `%ChocolateyInstall%\lib\mise` directory |
| Upgrade from previous layout (`choco upgrade mise -s . -y` from 2026.11.5) | removes the old `tools\x64` and `tools\arm64` directories, prints the `mise reshim --force` notice, points `%ChocolateyInstall%\bin\mise.exe` at `lib\mise\tools\mise\bin\mise.exe`, and leaves `mise --version` at `2026.12.9 windows-x64`; in a new PowerShell session, `Get-Command mise -All` has no `tools\x64` entry, `mise reshim --force` switches `%LOCALAPPDATA%\mise\shims` from `file` to `exe` (matching `mise-shim.exe` by SHA-256), and `mise doctor` reports `self_update_available: no` with `No problems found` |

Notes from this run:

- **Failed `--force --x86` reinstall over an installed package:** Chocolatey 2.8.0
  overwrites `.chocolatey\mise.2026.12.9\.files` with only the three files from
  the `.nupkg` before rolling back `lib\mise`. A subsequent `choco uninstall`
  then removes the shim and `.ignore` file but leaves `tools\mise\` behind. A
  normal install followed by uninstall removes `lib\mise` completely.
- **VC++ runtime:** the test machine already had the VC++ 2015–2022 x64
  redistributable (`v14.51.36247.00`) installed, so this run does not show that
  mise starts without it. The import tables do (see "Runtime").
- **ARM64 branch:** unverified — no Windows-on-ARM hardware was available.

## Maintenance notes

- Checksums are the hashes of the downloaded zips, checked against each release
  asset's `digest` when the release publishes one (see "Signature check").
- The archive's layout (`mise\bin\mise.exe`, `mise\bin\mise-shim.exe`) is fixed,
  so the install script checks for both files instead of searching for them. If
  upstream changes the layout, the install fails with the missing path.
- The icon is upstream's `docs/public/logo.svg` through jsDelivr; CPMR0076
  rejects raw GitHub URLs.
- The title is `mise-en-place`, the project's full name, rather than the bare
  id: CPMR0050 (title matches id exactly) is a Guideline.
- CPMR0010 is a plain string match for `cinst`, `choco install` and
  `choco upgrade` in the packaged scripts: keep them out of `mise/tools/`,
  comments included.
- Keep the description under 4,000 characters (CPMR0026).
- The CI test install runs on `windows-latest`, which has the VC++ runtime, so
  it would not notice a release that starts importing `vcruntime140.dll`. If a
  release's import table lists it, add the `vcredist140` dependency.
- When re-testing after a fix, run `choco pack` again. `choco install -s .`
  installs from the `.nupkg` in the directory, not from the working tree.
