# Changelog

## 2.0.0 - 2026-12-13

A rewrite from scratch. Nothing of 1.0 is run, shipped or copied (it is tagged `v0-legacy`). 1.0 built Windows images; 2.0 runs on the Windows you already have and builds no images.

- Phase 8: ship. README rewritten for v2 (quick start, safety, privacy, uninstall, troubleshooting, FAQ, third-party license table, disclaimers), CONTRIBUTING, SECURITY. Release zip with SHA-256 from `build/Build-Release.ps1` (git archive of the files a user needs) and a smoke test, `build/Test-Release.ps1`; a tag push builds both as a CI artifact and publishes nothing. `.gitattributes` gives Windows files CRLF on checkout.
- "Your score vs typical": `Compare-BenchKitBaseline` (CLI `typical`) puts each score next to the public `baselines.json` group for the same class, recipe and step (median, middle half, quarter, direction-aware verdict, groups of 5 or more only). Downloaded at most once a day and cached in `state/baselines.json`; offline falls back to the cache, then to No data. In the HTML report and, off the UI thread, on the Report tab. See docs/typical.md.
- Phase 0: reset. Old scripts removed, module scaffold (`src/BenchKit`), data, schema, tests, docs, full MIT license, CI on windows-latest (PSScriptAnalyzer and Pester, on Windows PowerShell 5.1 and PowerShell 7).
- Phase 1: detect and install. Hardware detection (CPU vendor and generation, P/E cores, X3D single or dual CCD, form factor, GPU) to a hardware class from `data/profiles`; `data/tools.json`; install, skip and list through winget or the publisher URL, with pinned hashes where the publisher gives one.
- Phase 2: tweaks. A small reversible set (power plan, Game DVR capture, sleep and display timeouts during runs) with detect, apply and undo, a crash-safe undo store and a restore point first.
- Phase 7: share server. Cloudflare Worker + one D1 table (`server/`): schema and personal-data checks, per-IP rate limit, global daily cap, duplicate drop, token-protected export. Daily GitHub Action opens one pull request of new results; merging rebuilds `baselines.json` (median and IQR, n >= 5) and a table on GitHub Pages. Not deployed: see docs/share-server.md.
- Phase 6: share client. `ConvertTo-BenchKitShare` (the exact whitelisted JSON, `schema/share.schema.json`), `Send-BenchKitResult` (asks, POSTs, outbox on failure), `Send-BenchKitOutbox` (retried at the start of every run), a once-per-run share question in the console and on the Run tab, and a working Share tab. `data/config.json` holds the submit URL (empty until Phase 7). See docs/share.md.
- Phase 5: background apps. Scan (Tray, Startup, Other) with 5 s of CPU, RAM, I/O and GPU load grouped by impact, polite close or explicit kill, crash-safe restore as the normal user, `Invoke-BenchKitRun -CloseBackground` with a `background` block in the result and report, Background tab and an after-run prompt. See docs/background.md.
- GPU: FurMark 2 (pinned, hashed zip) and Blender Benchmark CLI are installable and automated; `gpu` and `gpu-soak` recipes; GPU core, hot spot, memory temperature, power, clock and load peaks in the result, report and compare.
- GUI: dark theme by default, with a remembered Light mode toggle.
- Runs: Cinebench is closed once its score is printed, leftover tool processes are closed after each step, y-cruncher runs in a visible window, and the report shows peak CPU and GPU temperature per step.
- Phase 4: WPF window (Tools, Tweaks, Run, Report, Share placeholder) over the module, `BenchKit.ps1` launcher with console commands, `BenchKit.cmd`, `Show-BenchKitGui`.
- Phase 3: recipes (quick, standard, overnight), Cinebench 2026 and y-cruncher automation, sensor and WHEA capture, result JSON with schema, self-contained HTML report, notes, compare.

## 1.0.0 - Initial Release
- Added hardware-aware ISO builder
- Added BenchKit GUI
- Added Ventoy deployment
- Added First-Boot Optimizer
- Added Driver Helper
- Added Bench Session launcher
- Added OneDrive removal tools
- Added hardware profile export
