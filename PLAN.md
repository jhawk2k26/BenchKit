# BenchKit v2 plan

Read this file at the start of every session. Do the next unchecked phase only, tick its box, commit locally, then stop and report in under 10 lines: what changed, what is untested on real Windows, any decision here you disagree with. Do not restate this plan. Write files to disk instead of pasting them into chat. Keep source files small (aim under 300 lines) so edits stay cheap.

This plan builds v2.0 from scratch. The old code is tagged `v0-legacy` in Phase 0 and is never run, shipped or copied from.

No Windows shell available? Write the code and Pester tests anyway, run PSScriptAnalyzer and whatever tests work under pwsh, and list everything else as UNTESTED.

## What it is

A one-command Windows kit that installs benchmark and stress tools, runs a repeatable validation recipe, logs sensors, writes a pass/fail report, and (opt-in) shares an anonymized result to a public baseline dataset, so the next person with the same hardware can see what "normal" looks like.

One entry point: run `BenchKit.ps1` (GUI or CLI) on the Windows you already have. Before a run it can close background apps that skew scores, and afterwards it can put them back.

## Out of scope for v2.0

Building or distributing Windows images. Bundling or mirroring third-party binaries. BIOS, voltage or overclock changes. Driver installs. Debloat or app removal. Disabling, uninstalling or changing the autostart of any app. Stopping Windows services. Touching security software. Deleting OneDrive folders. User accounts or logins. Any server beyond the single submit endpoint. Linux.

## Hard rules

1. Runs on stock Windows PowerShell 5.1 and on pwsh 7. ASCII-only source. Paths come from `$PSScriptRoot`. Never assign `$profile` (automatic variable).
2. Third-party tools are fetched at run time from winget or the publisher's official URL. Never committed to the repo.
3. Every tweak has detect, apply and undo, and is listed before it runs. Create a restore point first (enable System Protection if it is off). `-WhatIf` works on everything that changes the system.
4. Nothing leaves the machine unless the user presses Share after seeing the exact JSON.
5. Shared JSON never contains serial numbers, hostname, username, MAC or IP, product key, or file paths. The server stores no IP addresses.
6. Before coding against any tool's CLI flags, version, license or download URL, any Cloudflare or GitHub feature, or listing "current" hardware platforms, check the live docs or search. Do not trust memory.
7. Dual-CCD X3D CPUs: never disable or remove Xbox Game Bar or Game Mode (AMD core parking depends on them).
8. Never push to GitHub, deploy to Cloudflare, or create tokens or secrets unless the owner says so. Prepare the exact commands instead.

## Tools: `data/tools.json`

All optional; recommended ones are pre-checked; anything already installed is detected and skipped.

Fields: `id, name, category, source (winget|url|detect), wingetId|url, recommended, automatable, license, commercialUse`.

winget IDs, verified against microsoft/winget-pkgs on 2026-12-11:

- `OCBase.OCCT.Personal`
- `REALiX.HWiNFO`
- `Guru3D.Afterburner`, `Guru3D.RTSS`
- `CPUID.CPU-Z`, `TechPowerUp.GPU-Z`
- `LibreHardwareMonitor.LibreHardwareMonitor`
- `CrystalDewWorld.CrystalDiskMark`, `CrystalDewWorld.CrystalDiskInfo`
- `Geeks3D.FurMark.2`

Not in winget: Cinebench 2026 (publisher URL; winget only carries `Maxon.CinebenchR23`), y-cruncher (official GitHub release), 3DMark (detect only).

Run and parse a score: Cinebench 2026 (has a CLI that prints the result to the console), y-cruncher. Install and launch only: OCCT, Afterburner, HWiNFO, FurMark, 3DMark.

## Sensors

The engine reads sensors through LibreHardwareMonitor's library plus CIM. HWiNFO's free edition has no command-line reporting or logging, so it is an optional install for humans, not a data source. During every run record peak temperatures, throttling, and WHEA-Logger events from the System log. Any WHEA event fails the run.

## Profiles: `data/profiles/*.json`

A profile is a hardware class, not a motherboard model. Match on CPU vendor and generation, hybrid P/E layout, X3D single or dual CCD, desktop or laptop, GPU vendor and generation. Each profile holds a tweak set, tool defaults, recipe overrides, notes, and an expected score band that is filled from shared data, never guessed. Ship classes for the current and previous desktop generations from AMD and Intel, one generic laptop class, and a GenericSafe fallback. Get the current platform list from a search first (rule 6).

## Recipes and output

Quick (about 10 min), Standard (about 1 h), Overnight. A recipe is an ordered list of steps: tool, arguments, duration, pass criteria. Each run writes `results/<timestamp>.json` (schema-versioned) and a self-contained HTML report: hardware, scores, peak temps, events, pass/fail, and a free-text notes field. A compare command diffs two results (before and after a change).

## Sharing loop

After each completed run, ask once, clearly and skippably, to share. Show the exact sanitized JSON first. No account needed.

- Client: POST the JSON to the submit endpoint (URL in `data/config.json`). On failure, keep it in a local outbox and retry on the next run.
- Server (`server/`, source in this repo): one Cloudflare Worker plus one D1 table on the owner's Cloudflare account. It checks size and schema, rate-limits per IP with the Workers Rate Limiting binding, enforces a global daily cap, drops duplicates, and stores the JSON as pending. Assume anyone can POST junk; nothing it accepts is public yet.
- Moderation: a scheduled GitHub Action pulls pending rows through a token-protected export route and opens one pull request per day with the new result files. The owner merging it is the moderation step.
- Dataset: on merge, an Action rebuilds `baselines.json` (median and IQR per class and recipe step, published only when n >= 5) and a GitHub Pages table. The app downloads `baselines.json` and shows "your score vs typical".
- Hostname: start on the Worker's workers.dev address. Before moving to a custom domain, confirm that zone's bot protection does not challenge non-browser clients.

## Phases

- [x] 0 Reset. Tag current HEAD `v0-legacy`. Remove the old scripts. Scaffold `src/BenchKit/` (psd1 + psm1), `data/`, `schema/`, `tests/`, `docs/`. Fix `.gitignore` (it ignores `*.psm1` and `*.psd1`). Replace LICENSE with the full MIT text, copyright line `Copyright (c) 2026 JHawk2k26, owner of WebPCDesigns`. CI on windows-latest: PSScriptAnalyzer + Pester.
- [x] 1 Detect and install. Hardware detection to class. `tools.json`. Install, skip, list via winget or URL.
- [x] 2 Tweaks. A small reversible set driven by profile (power plan, Game DVR capture, sleep and display timeouts during runs). Detect, apply, undo, restore point.
- [x] 3 Run and report. Recipes, Cinebench and y-cruncher automation, sensor and WHEA capture, JSON, HTML report, notes, compare.
- [x] 4 GUI. One WPF window over the module: Tools, Tweaks, Run, Report, Share. Full CLI parity.
- [x] 5 Background apps. Before a run, find what is running behind the benchmark, show its load, close what the user picks, and offer to bring it back afterwards.
  - Scan (`Get-BenchKitBackgroundApp`): processes in the user's session that are not part of Windows, tagged Tray (path matches an `ExecutablePath` under `HKCU\Control Panel\NotifyIconSettings`, the list the Windows 11 tray settings page reads), Startup (Run keys, Startup folder, logon scheduled tasks) or Other (any user process above the load threshold).
  - Load: sample each for about 5 s: CPU %, RAM, disk read/write rate, GPU % where the GPU Engine counter exists. Group High, Medium, Low impact. Thresholds, the never-touch list and known polite exit commands (such as `OneDrive.exe /shutdown`) live in `data/background.json`.
  - Never listed, never closed: Windows processes and services, security software, driver and audio service processes, BenchKit, LibreHardwareMonitor, the tools a recipe uses, and Xbox Game Bar / Game Mode on dual-CCD X3D CPUs (rule 7).
  - Close (`Stop-BenchKitBackgroundApp`, `-WhatIf`): polite by default (the app's own exit command, else a close message to its windows). Kill is a separate explicit choice with an unsaved-work warning. Before closing, save each app's path and command line to `state/background.json` so a crash or killed BenchKit still offers to restore them. Rescan right before the run and flag apps that came back by themselves.
  - After the run the window stays on a prompt: Restart them (relaunch as the normal user, not elevated), Keep them off (with a warning that they stay closed only until restart or reboot; nothing is disabled), Run again (same recipe, apps still closed). `Start-BenchKitBackgroundApp` restores. The CLI asks the same question.
  - Run integration: `Invoke-BenchKitRun -CloseBackground` (or `-BackgroundId`). Result JSON gets a `background` block: names of closed apps and user-session CPU and RAM load before and after. Names only, no paths. The report shows it.
  - GUI: a Background tab (grid grouped by impact; Scan, Close, Kill, Restore) and the post-run prompt on the Run tab. Full CLI parity.
  - Known limits, documented: no supported API lists tray icons on Windows 11 (the toolbar trick broke in 22H2) and `NotifyIconSettings` is undocumented and includes apps that once had an icon, so expect misses; apps relaunched by their own service (Armoury Crate, iCUE, G Hub) come back and v1 only reports it; relaunching unelevated from elevated BenchKit needs a one-shot Limited scheduled task; saved command lines may carry one-time flags; 5 s sampling is a snapshot; per-process GPU counters may be missing or localized; Windows' own work (Update, Search indexer, Defender scan) is a read-only warning, never stopped.
  - Tests: Pester with mocked processes, registry and counters, including the never-touch list, the crash-restore file and `-WhatIf`. A real close and restore of OneDrive on the owner's PC is manual and listed as untested until done.
- [ ] 6 Share, client side. Result schema, sanitizer, Share dialog, POST, outbox. Test against a local mock.
- [ ] 7 Share, server side. Worker, D1 table, rate limit, daily cap, export route, daily pull-request Action, `baselines.json`, Pages. Test locally; the owner deploys.
- [ ] 8 Ship. README (what and why, 60-second quick start, screenshots, safety, FAQ, third-party license table, privacy note, disclaimers below), CONTRIBUTING, SECURITY, CHANGELOG, release zip with SHA256, tag `v2.0.0`.

## Done means

On a fresh Windows 11 VM, one documented command installs the tools, the Quick recipe passes, the report opens, and a shared result is accepted by the endpoint and appears in the next moderation pull request. CI is green. The README claims nothing the code does not do.

## README disclaimers (cover all of these)

- Use at your own risk; no warranty (MIT).
- Stress tests can crash an unstable system, overheat it, or lose unsaved data. Save your work and watch temperatures.
- BenchKit changes no BIOS, voltage or clock settings. MSI Afterburner can; what you do with it is on you.
- Not affiliated with Maxon, OCBase, MSI, Guru3D, REALiX, UL, Microsoft or any other publisher. Trademarks belong to their owners.
- Third-party tools are downloaded from their publishers under their own licenses. Several (HWiNFO free, OCCT Personal) are for personal, non-commercial use only.
- No Windows images are distributed. You need your own Windows license and ISO.
- Nothing is uploaded unless you press Share, and you see exactly what is sent first. Shared results go to a server run by the maintainer, which keeps that JSON and nothing else: no IP address, no account. Accepted results become part of a public dataset.
