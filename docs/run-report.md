# Run and report (Phase 3)

```powershell
Import-Module .\src\BenchKit\BenchKit.psd1
Install-BenchKitTool -Id cinebench, ycruncher, lhm      # the tools the CPU recipes drive
Install-BenchKitTool -Id furmark, blender               # the GPU recipes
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
| gpu | idle 30 s, FurMark 2 benchmark (1080p preset), Blender Benchmark (monster, junkshop, classroom), FurMark stress 10 min at 1440p | ~15 min, plus ~400 MB of Blender downloads the first time |
| gpu-soak | idle 30 s, FurMark 2 benchmark (1440p preset), FurMark stress 60 min at 1440p | ~70 min |

Times depend on the hardware. A step is `idle`, `cinebench` (`test` single or multi, `minDurationSec`), `ycruncher-bench` (`size`), `ycruncher-stress` (`durationSec` total, `perTestSec`, optional `memory` like `8G`), `furmark-bench` (`api` gl or vk, `preset` 1080, 1440 or 2160), `furmark-stress` (`api`, `width`, `height`, `durationSec`) or `blender` (`blenderVersion`, `device` auto, OPTIX, CUDA, HIP, ONEAPI or CPU, `scenes`). Every tool step has a `timeoutSec`; past it the process tree is killed and the step fails. When a tool step ends, anything still running from that tool's folder is closed (the log says so), so it cannot eat the next step's CPU. Cinebench is closed as soon as its `CB` score line appears, because it otherwise stays open until someone closes it. y-cruncher runs in a visible console window of its own (`Helpers/Invoke-ConsoleCapture.ps1` under conhost) so you can watch it; BenchKit reads that window's text when it exits.

A profile can change any step field or the `pass` block with `recipeOverrides`, for example `{ "quick": { "yc-stress": { "durationSec": 600 }, "pass": { "maxCpuTempC": 95 } } }`.

Command lines (checked 2026-12-12 against Maxon's tech-info page and y-cruncher's `Command Lines.txt`):

- Cinebench: `cmd /c start "parentconsole" /b /wait Cinebench.exe g_CinebenchCpuXTest=true [g_CinebenchMinimumTestDuration=N]` (Cpu1Test for single).
- y-cruncher bench: `y-cruncher.exe skip-warnings pause:-2 bench 1b -od:0 -o <results>\<stamp>\yc-bench-output`
- y-cruncher stress: `y-cruncher.exe skip-warnings pause:-2 stress [-M:8G] -D:60 -TL:300`
- FurMark 2 (flags from https://geeks3d.com/furmark/command-line/, checked 2026-12-13): `furmark.exe --demo furmark-gl --benchmark --no-score-box --p1080` (presets run fullscreen for 60 s); stress swaps the preset for `--width 2560 --height 1440 --duration-ms 600000 --max-time 600` (windowed; presets ignore `--duration-ms`). Both print a `[ Demo Quick Stats ]` block to stdout with `- SCORE : <n>`, which BenchKit reads. FurMark also appends every run to `_scores.csv` next to `furmark.exe`; the zip ships that file with the author's own rows, so BenchKit never reads it.
- Blender Benchmark: `Helpers\Invoke-BlenderBenchmark.ps1` runs `benchmark-launcher-cli blender download 4.5.0`, `scenes download --blender-version 4.5.0 monster junkshop classroom`, then `benchmark monster junkshop classroom --blender-version 4.5.0 --device-type OPTIX --json`, saving the JSON as `<results>\<stamp>\blender.json`, with the launcher's cache in `tools\blender-cache`. `device` auto picks OPTIX for NVIDIA, HIP for Radeon, ONEAPI for Arc, else CPU. The score is Blender's own: samples per minute summed over the scenes.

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

Peak CPU and GPU temperature come from `LibreHardwareMonitorLib.dll`, found in the winget package folder or Program Files, sampled every 5 s. Each step also records its own peaks (`peakCpuTempC`, `peakGpuTempC`), shown as columns in the report's Steps table; results saved before 2026-12-13 have none. Without elevation it usually cannot read CPU temperatures; without LHM nothing is recorded and the report says so. The lowest value of Windows' `% Performance Limit` counter (Processor Information, `_Total`) is recorded as a throttling hint; below 100 means Windows saw the CPU held under its nominal performance at some point. It never fails a run on its own. `peakGpuTempC` is the hottest GPU sensor of any kind (usually the hot spot or memory junction). `sensors.gpu` adds the first GPU's peak core, hot spot and memory temperature, board power (W), core clock (MHz) and load (%), each from LHM's sensor of that name (`GPU Core`, `GPU Hot Spot`, `GPU Memory Junction`, `GPU Package`); the report and compare show them when present. Without elevation it usually cannot read CPU temperatures; without LHM nothing is recorded and the report says so. The lowest value of Windows' `% Performance Limit` counter (Processor Information, `_Total`) is recorded as a throttling hint; below 100 means Windows saw the CPU held under its nominal performance at some point. It never fails a run on its own.

## Known limits

- Cinebench 2026's console score format is not documented. The parser reads the last `CB <number>` line (the format earlier Cinebench builds print). If 2026 prints something else, the step is `Unknown`, never a made-up score; check `results/<stamp>/cb-*.out.txt` and fix the regex in `BenchKitStepCommand.ps1`.
- Whether Cinebench's console text reaches the redirected file through `cmd /c start /b /wait` is untested.
- y-cruncher stress error detection matches lines such as `failed`, `mismatch`, `errors detected`; the exit code and WHEA are the stronger signals.
- FurMark 2.10.2's score line was checked on a real run (2026-12-13, RTX 5080: 1080p preset 22935, 720p 30 s stress 17388). `--log-gpu-data` wrote no CSV on that run, so BenchKit does not pass it; LHM records the GPU instead.
- Blender Benchmark was checked on a real run (2026-12-13, launcher 3.3.0, Blender 4.5.0, RTX 5080 OptiX: monster 4775, junkshop 2546, classroom 2472, total 9793 samples/min; about 2 minutes plus ~900 MB of first-run downloads). download.blender.org answers scripted downloads with a Cloudflare challenge, so the launcher zip comes from the mirrors.dotsrc.org Blender mirror, pinned to the SHA256 two mirrors agreed on; the exe is signed by Blender Foundation. The launcher's own Blender and scene downloads come from opendata.blender.org and were not blocked. BenchKit keeps the launcher's cache in `tools\blender-cache`, because a Blender in the default `%LOCALAPPDATA%` cache failed to start with a side-by-side error on that run.
- Cinebench 2026 has no GPU test on its command line, so GPU benchmarking uses FurMark 2 and Blender.

## Runs that never finished

A run writes `results/<stamp>/progress.json` before it changes anything and after every step, and deletes it once the result is saved. If the PC crashes, loses power, or BenchKit is killed (closing its console window does that), the file stays. The next run, or the window opening, turns it into `results/<stamp>.json`:

- **Fail** when Windows logged an unexpected shutdown (Kernel-Power 41) after the run started: a crash, freeze or power loss during a stress test is the instability BenchKit is there to catch. WHEA errors logged up to 10 minutes after that (fatal errors are written at the next boot) are included.
- **Aborted** when there was no crash: BenchKit itself was closed or killed.

The result keeps the steps that finished, the peak temperatures up to the last completed step, and an `interrupted` block naming the step it died in. Run tweaks the dead run left in the undo store are undone at the same time. A progress file whose process is still running is left alone.

## How the Cinebench score is captured

Cinebench prints its result (`CB 8665.19 (0.00)`) only to the console it attaches to, as Maxon's `start "parentconsole" /b /wait` recipe sets up. It never writes it to stdout or a file, so redirecting its output gives an empty file. BenchKit therefore runs it through `src/BenchKit/Helpers/Invoke-CinebenchConsole.ps1`, started with Windows PowerShell in a hidden console of its own; after Cinebench exits, the helper saves that console's text as `results/<stamp>/<step>.out.txt`, which the parser reads. A `minDurationSec` of 0 leaves Cinebench's own default minimum (about 10 minutes on the multi test, judging by real runs); the quick recipe uses 1 for a single pass.
