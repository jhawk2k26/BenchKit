# Tweaks (Phase 2)

```powershell
Import-Module .\src\BenchKit\BenchKit.psd1
Get-BenchKitTweak | Format-Table Id, Scope, Status, Current, Target, Pending   # your class's set
Get-BenchKitTweak -All                                                         # whole catalog
Invoke-BenchKitTweak -WhatIf                     # shows the list, changes nothing
Invoke-BenchKitTweak                             # elevated: one prompt, restore point, apply
Invoke-BenchKitTweak -Scope Run -Confirm:$false  # only the during-a-run tweaks
Undo-BenchKitTweak                               # put back everything BenchKit changed, newest first
New-BenchKitRestorePoint -WhatIf
```

## The set (`data/tweaks.json`)

| Id | Kind | Scope | What it does |
|---|---|---|---|
| `power-plan-high` | powerPlan | persistent | Active plan to High performance. `Satisfied` (left alone) when the active plan already has the High performance personality, as Ultimate Performance and any plan copied from it or from High performance do; read from the hidden personality setting with `powercfg /qh`, and if that cannot be read the plan is switched as normal. `Unavailable` when Windows does not list that plan (Modern Standby PCs only expose Balanced); BenchKit never creates or unhides plans. |
| `power-plan-balanced` | powerPlan | persistent | Active plan to Balanced (AMD's recommendation for Ryzen and dual-CCD X3D). |
| `game-dvr-capture-off` | registry (HKCU) | persistent | `AppCaptureEnabled=0` and `HistoricalCaptureEnabled=0` under `HKCU\Software\Microsoft\Windows\CurrentVersion\GameDVR`. Game Bar and Game Mode are not touched. |
| `no-sleep-during-run` | powerSetting | run | AC sleep timeout to never in the active plan. |
| `no-display-off-during-run` | powerSetting | run | AC display timeout to never in the active plan. |

Profiles pick from this list: Intel desktop classes get High performance; AMD classes get Balanced; dual-CCD X3D classes get no registry tweaks at all (rule 7); laptop and GenericSafe get only the run-scoped timeouts.

## How it is safe

- Detect, apply and undo for every tweak. Detection reads only GUIDs and hex values from `powercfg`, so it works in any Windows language.
- `Invoke-BenchKitTweak` prompts once with the full list (current -> target). `-WhatIf` lists and stops.
- A restore point comes first (`SystemRestore` WMI, which is what `Checkpoint-Computer` uses, so 5.1 and 7 behave the same). System Protection is switched on for the system drive if it is off. Windows allows one restore point per 24 hours by default; a point from the last 24 hours is reused and reported as `Reused`. If the restore point fails, nothing is applied. This needs an elevated PowerShell.
- What was there before is written to `state/tweaks.json` (gitignored) before each change, so undo survives a crash or reboot. Tweaks already at the target are left alone and not recorded, so undo never touches them. A tweak that fails halfway is rolled back on the spot.
- Run-scoped tweaks are meant to be applied at the start of a run and undone at the end; Phase 3 wires that into recipes.

## Known limits

- A registry key that did not exist is created and left (empty) after undo; only the values are removed.
- Power settings are restored into the plan they were written to, even if you switched plans since.
