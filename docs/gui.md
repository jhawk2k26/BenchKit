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
| Run | pick a recipe, see its steps, notes, start, stop | `Get-BenchKitRecipe`, `Invoke-BenchKitRun` (`-Notes`, `-NoTweaks`, `-OpenReport`, `-WhatIf`) |
| Report | list results, open or save the HTML report, edit notes, compare two runs | `Get-BenchKitResult`, `Export-BenchKitReport`, `Set-BenchKitResultNote`, `Compare-BenchKitResult` |
| Share | placeholder, button disabled | none yet (Phase 6). Nothing is uploaded. |

The header shows the detected hardware and class (`Get-BenchKitHardware`, `Get-BenchKitClass`), the version (`Get-BenchKitInfo`) and whether the session is elevated. Tweaks and CPU temperatures need elevation; "Restart as administrator" relaunches the window through a UAC prompt.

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
| results, report, note, compare | `Get-BenchKitResult`, `Export-BenchKitReport`, `Set-BenchKitResultNote`, `Compare-BenchKitResult` |

## Parity, and where it stops

`tests/Gui.Tests.ps1` fails if an exported function has no control in the window or no launcher command. Parity is per function. These parameters are console-only, on purpose:

- `Get-BenchKitResult -Path` and `-Last`: the window lists everything in `results/`.
- `-Class` with a hand-made class object: the window always uses the detected class.
- `-NoStatus` on the list commands, `New-BenchKitRestorePoint -Description`, `Export-BenchKitReport` on a result outside `results/`.
- `Undo-BenchKitTweak -Scope`: the window undoes checked tweaks or everything.
