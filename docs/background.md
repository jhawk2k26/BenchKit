# Background apps (Phase 5)

Before a run BenchKit can find what is running behind the benchmark, show how much it loads the PC, close what you pick, and bring it back afterwards.

```powershell
.\BenchKit.ps1 apps                                  # Get-BenchKitBackgroundApp: list with load and impact
.\BenchKit.ps1 close-apps -Id onedrive,steam -WhatIf # Stop-BenchKitBackgroundApp: what would be closed, and how
.\BenchKit.ps1 run -CloseBackground                  # close High and Medium impact apps, run, then ask
.\BenchKit.ps1 run -BackgroundId onedrive -AfterRun Restart
.\BenchKit.ps1 apps -Closed                          # what BenchKit closed and has not restored
.\BenchKit.ps1 restore-apps                          # Start-BenchKitBackgroundApp
```

In the window: the **Background** tab (Scan, Preview close, Close checked, Kill checked, Restore closed apps; the grid is grouped by impact) and, on the **Run** tab, "Close the apps checked on the Background tab first". After a run that left apps closed, the Run tab shows **Restart them**, **Keep them off** and **Run again**. The console asks the same question (`-AfterRun Ask`, the default).

## What is listed

Only processes in your own Windows session, owned by you, that are not part of Windows. Each app (all processes from one .exe) is tagged:

- **Tray**: its path is under `HKCU\Control Panel\NotifyIconSettings`, the list the Windows 11 tray settings page reads.
- **Startup**: a Run key (HKCU, HKLM, WOW6432Node), either Startup folder, or a scheduled task with a logon trigger starts it.
- **Other**: anything else, listed only above the `listOther` threshold.

Load is sampled for about 5 s: CPU % of all logical processors, RAM (working set), I/O rate (read plus write, all I/O the process does), and GPU % from the `GPU Engine` counter (the busiest engine type). Impact is High or Medium when any value reaches that threshold, else Low. Thresholds live in `data/background.json`. High and Medium are pre-checked; `-CloseBackground` closes those.

**Never listed, never closed**: anything under the Windows folder (DriverStore included), security software (Security Center's list plus known names), driver and audio helpers, BenchKit's own folder and tools, LibreHardwareMonitor, HWiNFO, OCCT, Afterburner and the other tools in `tools.json`, PowerShell and the app hosting BenchKit, and Xbox Game Bar on every CPU (PLAN rule 7 needs it on dual-CCD X3D; closing it elsewhere buys nothing). `Stop-BenchKitBackgroundApp` rescans and refuses any id that is not on that list.

Windows' own work (Update installing, the Search indexer, a Defender scan) shows up as a "Windows is busy" warning. It is never stopped.

## Closing

1. The app's path and command line are written to `state/background.json` first, so a crash or a killed BenchKit still knows what to bring back.
2. Polite: the app's own exit command from `data/background.json` (`OneDrive.exe /shutdown`), run as the normal user, else `WM_CLOSE` to every top-level window of the app (tray apps have hidden ones). Then up to 10 s of waiting.
3. An app that stays open is reported as StillRunning and taken off the list. **Kill** is a separate button (and `-Kill`): it ends the process tree and loses unsaved work, so it asks first.

Nothing is disabled, uninstalled or removed from startup, and no service is stopped. Right before the run BenchKit rescans and warns about apps that came back by themselves; it does not fight them.

## Afterwards

- **Restart them**: each app is started again from its saved command line, as the normal user. From an elevated BenchKit that goes through a one-shot scheduled task at Limited run level (`cmd /c start`, so the task ends at once and is deleted).
- **Keep them off**: they stay closed until you restore them or Windows restarts. After a reboot the saved list is dropped with a warning.
- **Run again**: same recipe, nothing new closed, the question comes back at the end.

The result JSON gets a `background` block: `closed`, `notClosed`, `cameBack`, `stillClosed` (names only, never paths) and the whole session's CPU and RAM load before and after. The HTML report shows it.

## Known limits

- No supported API lists tray icons on Windows 11 (the toolbar trick broke in 22H2). `NotifyIconSettings` is undocumented and keeps apps that once had an icon, so it is only matched against running processes. Expect misses both ways.
- Apps relaunched by their own service (Armoury Crate, iCUE, G Hub, Razer) come back. BenchKit notes it and does nothing more.
- A saved command line can carry a one-time flag; an app that is not running a few seconds after restart is reported as NotBack.
- 5 s is a snapshot. Per-process GPU counters are missing on some drivers and have localized names on non-English Windows; GPU % is then blank.
- The restart runs as the account running BenchKit. With over-the-shoulder UAC (a different admin account) that is the wrong user; start the apps yourself.
- `OneDrive.exe /shutdown` is community-documented, not in Microsoft's docs.

## Untested on real Windows

A real close and restore (OneDrive is the planned first test, done by hand) has not been run yet. The scan itself has been run read-only on the owner's PC on 5.1 and 7.
