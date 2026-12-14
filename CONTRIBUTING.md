# Contributing to BenchKit

Thanks for helping. Issues and pull requests are welcome at https://github.com/jhawk2k26/BenchKit.

## Good first contributions

- A score parser fix: attach the raw `results\<stamp>\<step>.out.txt` and say which tool version printed it.
- A hardware class (`data/profiles/*.json`) for a platform BenchKit does not know yet. Say where the platform list came from.
- A background app's polite exit command (`data/background.json`), with a link to where the publisher documents it.
- Docs that say something the code does not do, or that leave out something it does.

## Ground rules

These come from [PLAN.md](PLAN.md) and are checked in review:

- Runs on stock Windows PowerShell 5.1 and on PowerShell 7. ASCII-only source. Paths come from `$PSScriptRoot`. Never assign `$profile`.
- No third-party binaries in the repository. Tools are fetched at run time from winget or the publisher's official URL, pinned to a hash where the publisher gives one.
- Every change to the system has detect, apply and undo, is listed before it runs, and supports `-WhatIf`.
- Nothing leaves the machine unless the user presses Share after seeing the exact JSON. Shared JSON never holds serial numbers, host or user name, MAC or IP, product keys or file paths.
- No BIOS, voltage or clock changes, driver installs, debloat, app removal, autostart changes, stopped services or security software changes.
- Check live docs before coding against a tool's command line, version, license or download URL. Say in the pull request where you checked and when.
- Keep files small (under about 300 lines) and every public function in the GUI and the launcher (tests/Gui.Tests.ps1 checks this).

## Before you open a pull request

```powershell
Install-Module Pester -MinimumVersion 5.7.1 -Scope CurrentUser
Install-Module PSScriptAnalyzer -Scope CurrentUser
Invoke-ScriptAnalyzer -Path . -Recurse -Settings .\PSScriptAnalyzerSettings.psd1   # must print nothing
Invoke-Pester .\tests                                                             # in pwsh 7 and in Windows PowerShell 5.1
```

If you touched `server/`: `cd server; npm ci; npm test` (Node 24).

Tests must not reach the network, install anything or change the PC: mock it, or use `-WhatIf`. Say in the pull request what you could only test by hand, and on which Windows.

## Releases

See [docs/release.md](docs/release.md). Only the maintainer tags releases.

## License

By contributing you agree that your contribution is released under the MIT License in [LICENSE](LICENSE).
