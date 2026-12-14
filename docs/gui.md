# GUI and launcher (Phase 4)

```powershell
.\BenchKit.ps1                  # open the window
.\BenchKit.ps1 help             # list the console commands
.\BenchKit.ps1 run -Recipe quick -WhatIf
```

Double-click `BenchKit.cmd` to open the window without typing anything. It starts Windows PowerShell with `-ExecutionPolicy Bypass` for that one process and changes no system setting.

## The window

One WPF window (`src/BenchKit/Gui/MainWindow.xaml`) over the module. It has no logic of its own: every button runs the same public command the console uses, and every "Preview" button is that command with `-WhatIf`.

| Tab | Does | Commands behind it |
|---|---|---|
| Tools | list, check, install | `Get-BenchKitTool`, `Install-BenchKitTool` (`-Force`, `-WhatIf`) |
| Tweaks | list by class or all, by scope; apply, undo, restore point | `Get-BenchKitTweak`, `Invoke-BenchKitTweak`, `Undo-BenchKitTweak`, `New-BenchKitRestorePoint` |
| Background | scan apps with their load (grouped by impact), close, kill, restore | `Get-BenchKitBackgroundApp`, `Stop-BenchKitBackgroundApp` (`-Kill`, `-WhatIf`), `Start-BenchKitBackgroundApp` |
| Run | pick a recipe, see its steps, notes, close checked background apps, start, stop; afterwards Restart them, Keep them off, Run again | `Get-BenchKitRecipe`, `Invoke-BenchKitRun` (`-Notes`, `-NoTweaks`, `-OpenReport`, `-BackgroundId`, `-WhatIf`) |
| Report | list results, open or save the HTML report, edit notes, compare two runs, the picked run vs typical | `Get-BenchKitResult`, `Export-BenchKitReport`, `Set-BenchKitResultNote`, `Compare-BenchKitResult`, `Compare-BenchKitBaseline` |
| Share | the exact JSON for the run picked on the Report tab, Share, the outbox, the after-run offer | `ConvertTo-BenchKitShare`, `Send-BenchKitResult`, `Send-BenchKitOutbox` (see share.md) |

The window is dark by default. "Light mode" in the top-right corner switches it to light at once, and the choice is remembered in `state/gui.json` (gitignored, next to the tweak undo store). The colours are brushes in the XAML's resources, and `Set-BenchKitGuiTheme` swaps them; the title bar follows on Windows 10 20H1 and later. Message boxes and file dialogs are drawn by Windows and keep its own theme.

The header shows the detected hardware and class (`Get-BenchKitHardware`, `Get-BenchKitClass`), the version (`Get-BenchKitInfo`) and whether the session is elevated.

Tweaks, the restore point and CPU temperatures (LibreHardwareMonitor's driver) need admin rights, so opening the window unelevated asks once through UAC and reopens it elevated. Decline and it opens without admin; "Restart as administrator" asks again later. `Show-BenchKitGui -NoElevate` (or `.\BenchKit.ps1 gui -NoElevate`) never asks. Elevated, winget installs in machine scope, which is the one scope it allows for portable tools from an admin window.

Why not run unelevated and elevate only the steps that need it: a run needs admin for temperatures from start to end, so it would live in a separate elevated process, and an unelevated window cannot stop or kill an elevated one. Stop, closing the window and the run's cleanup would all depend on cross-process signalling. One prompt up front keeps every job in one process.

Work runs in a background runspace, one job at a time, so the window stays responsive. Stop behaves like Ctrl+C in the console: a run kills its tool, undoes its run tweaks and saves an Aborted result. Closing the window during a job asks first, then waits for that cleanup.

Before anything changes the PC the window asks, with the list: the tools to install, the tweaks to apply with current and target values (and that a restore point comes first), the recipe to run with the crash and data-loss warning.

## Console commands

`BenchKit.ps1 <command> [parameters]` passes the parameters to the function unchanged.

| Command | Function |
|---|---|
| gui (default) | `Show-BenchKitGui` |
| info, hardware, class | `Get-BenchKitInfo`, `Get-BenchKitHardware`, `Get-BenchKitClass` |
| tools, install | `Get-BenchKitTool`, `Install-BenchKitTool` |
| tweaks, apply, undo, restore-point | `Get-BenchKitTweak`, `Invoke-BenchKitTweak`, `Undo-BenchKitTweak`, `New-BenchKitRestorePoint` |
| recipes, run | `Get-BenchKitRecipe`, `Invoke-BenchKitRun` |
| results, report, note, compare, typical | `Get-BenchKitResult`, `Export-BenchKitReport`, `Set-BenchKitResultNote`, `Compare-BenchKitResult`, `Compare-BenchKitBaseline` |
| share-json, share, outbox | `ConvertTo-BenchKitShare`, `Send-BenchKitResult`, `Send-BenchKitOutbox` |
| apps, close-apps, restore-apps | `Get-BenchKitBackgroundApp`, `Stop-BenchKitBackgroundApp`, `Start-BenchKitBackgroundApp` |

## Parity, and where it stops

`tests/Gui.Tests.ps1` fails if an exported function has no control in the window or no launcher command. Parity is per function. These parameters are console-only, on purpose:

- `Get-BenchKitResult -Path` and `-Last`: the window lists everything in `results/`.
- `-Class` with a hand-made class object: the window always uses the detected class.
- `-NoStatus` on the list commands, `New-BenchKitRestorePoint -Description`, `Export-BenchKitReport` on a result outside `results/`.
- `Undo-BenchKitTweak -Scope`: the window undoes checked tweaks or everything.
- `Get-BenchKitBackgroundApp -SampleSec` and `-NoSample`, `Start-BenchKitBackgroundApp -Id`: the window samples 5 s and restores everything.
- `Invoke-BenchKitRun -CloseBackground` and `-AfterRun`: the window closes the apps checked on the Background tab and asks on the Run tab.
