# Run and report (Phase 3)

```powershell
Import-Module .\src\BenchKit\BenchKit.psd1
Install-BenchKitTool -Id cinebench, ycruncher, lhm      # the tools the recipes drive
Get-BenchKitRecipe | Format-Table Id, Name, Description
Invoke-BenchKitRun -WhatIf                              # list steps and run tweaks, change nothing
Invoke-BenchKitRun -Recipe quick -Notes 'stock' -OpenReport   # run elevated for CPU temps
Get-BenchKitResult -Last 5 | Format-Table startedAt, status, @{ n = 'recipe'; e = { $_.recipe.id } }
Get-BenchKitResult -Last 1 | Set-BenchKitResultNote -Notes 'Room 27 C' -Append
Get-BenchKitResult -Last 1 | Export-BenchKitReport -Open
$r = Get-BenchKitResult -Last 2; Compare-BenchKitResult $r[1] $r[0] | Format-Table
```

## Recipes (`data/recipes.json`)

| Recipe | Steps | Rough time |
|---|---|---|
| quick | idle 30 s, Cinebench multi (one pass), y-cruncher bench 1b, y-cruncher stress 5 min | ~10 min |
| standard | idle 60 s, Cinebench single, Cinebench multi (10 min minimum), y-cruncher 2.5b, stress 30 min | ~1 h |
| overnight | as standard, Cinebench multi 30 min, stress 6 h | ~7 h |

Times depend on the CPU. A step is `idle`, `cinebench` (`test` single or multi, `minDurationSec`), `ycruncher-bench` (`size`) or `ycruncher-stress` (`durationSec` total, `perTestSec`, optional `memory` like `8G`). Every tool step has a `timeoutSec`; past it the process tree is killed and the step fails. When a tool step ends, anything still running from that tool's folder is closed (the log says so), so it cannot eat the next step's CPU. Cinebench is closed as soon as its `CB` score line appears, because it otherwise stays open until someone closes it. y-cruncher runs in a visible console window of its own (`Helpers/Invoke-ConsoleCapture.ps1` under conhost) so you can watch it; BenchKit reads that window's text when it exits.

A profile can change any step field or the `pass` block with `recipeOverrides`, for example `{ "quick": { "yc-stress": { "durationSec": 600 }, "pass": { "maxCpuTempC": 95 } } }`.

Command lines (checked 2026-12-12 against Maxon's tech-info page and y-cruncher's `Command Lines.txt`):

- Cinebench: `cmd /c start "parentconsole" /b /wait Cinebench.exe g_CinebenchCpuXTest=true [g_CinebenchMinimumTestDuration=N]` (Cpu1Test for single).
- y-cruncher bench: `y-cruncher.exe skip-warnings pause:-2 bench 1b -od:0 -o <results>\<stamp>\yc-bench-output`
- y-cruncher stress: `y-cruncher.exe skip-warnings pause:-2 stress [-M:8G] -D:60 -TL:300`

## Pass and fail

- A step passes when its tool exits 0, did not time out, printed no error line, and (benchmarks) printed a score.
- `Fail`: any failed step, any WHEA-Logger event in the System log since the run started, or a peak temperature over `pass.maxCpuTempC` / `maxGpuTempC` (both `null` by default: reported, not judged).
- `Incomplete`: a skipped tool, a benchmark whose score could not be read (`Unknown`), an unreadable System log, or a temperature limit with no temperature recorded.
- `Aborted`: stopped early (Ctrl+C or an error). Tweaks are still undone and the result is still written.

## Output

- `results/<yyyyMMdd-HHmmss>.json`: schema in `schema/result.schema.json` (`schemaVersion` 1). Holds no file paths, serials, hostname or user name. Hardware is the Phase 1 detection object.
- `results/<stamp>.html`: one self-contained page (inline CSS, no scripts, no network). All values HTML-encoded.
- `results/<stamp>/`: raw console logs per step (`<step>.out.txt`, `.err.txt`) and y-cruncher's validation file. Not referenced from the JSON.

## Sensors

Peak CPU and GPU temperature come from `LibreHardwareMonitorLib.dll`, found in the winget package folder or Program Files, sampled every 5 s. Each step also records its own peaks (`peakCpuTempC`, `peakGpuTempC`), shown as columns in the report's Steps table; results saved before 2026-12-13 have none. Without elevation it usually cannot read CPU temperatures; without LHM nothing is recorded and the report says so. The lowest value of Windows' `% Performance Limit` counter (Processor Information, `_Total`) is recorded as a throttling hint; below 100 means Windows saw the CPU held under its nominal performance at some point. It never fails a run on its own.

## Known limits

- Cinebench 2026's console score format is not documented. The parser reads the last `CB <number>` line (the format earlier Cinebench builds print). If 2026 prints something else, the step is `Unknown`, never a made-up score; check `results/<stamp>/cb-*.out.txt` and fix the regex in `BenchKitStepCommand.ps1`.
- Whether Cinebench's console text reaches the redirected file through `cmd /c start /b /wait` is untested.
- y-cruncher stress error detection matches lines such as `failed`, `mismatch`, `errors detected`; the exit code and WHEA are the stronger signals.
- No GPU benchmark step yet: Maxon documents no GPU flag for Cinebench 2026's command line.

## Runs that never finished

A run writes `results/<stamp>/progress.json` before it changes anything and after every step, and deletes it once the result is saved. If the PC crashes, loses power, or BenchKit is killed (closing its console window does that), the file stays. The next run, or the window opening, turns it into `results/<stamp>.json`:

- **Fail** when Windows logged an unexpected shutdown (Kernel-Power 41) after the run started: a crash, freeze or power loss during a stress test is the instability BenchKit is there to catch. WHEA errors logged up to 10 minutes after that (fatal errors are written at the next boot) are included.
- **Aborted** when there was no crash: BenchKit itself was closed or killed.

The result keeps the steps that finished, the peak temperatures up to the last completed step, and an `interrupted` block naming the step it died in. Run tweaks the dead run left in the undo store are undone at the same time. A progress file whose process is still running is left alone.

## How the Cinebench score is captured

Cinebench prints its result (`CB 8665.19 (0.00)`) only to the console it attaches to, as Maxon's `start "parentconsole" /b /wait` recipe sets up. It never writes it to stdout or a file, so redirecting its output gives an empty file. BenchKit therefore runs it through `src/BenchKit/Helpers/Invoke-CinebenchConsole.ps1`, started with Windows PowerShell in a hidden console of its own; after Cinebench exits, the helper saves that console's text as `results/<stamp>/<step>.out.txt`, which the parser reads. A `minDurationSec` of 0 leaves Cinebench's own default minimum (about 10 minutes on the multi test, judging by real runs); the quick recipe uses 1 for a single pass.
