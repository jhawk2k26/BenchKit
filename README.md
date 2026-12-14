# BenchKit

A one-command Windows kit that installs benchmark and stress tools, runs a repeatable validation recipe, logs sensors, writes a pass/fail report and, only if you choose, shares an anonymized result to a public dataset, so the next person with the same hardware can see what "normal" looks like.

You run it on the Windows you already have. It needs no account and changes no BIOS, voltage or clock settings.

![The BenchKit window, Run tab](docs/images/run-tab.png)

## Why

Is your new build stable? Did that BIOS update, cooler or undervolt make things better or worse? Is your Cinebench score normal for your CPU? Answering this usually means installing half a dozen tools by hand, running them in some order you have to remember, and comparing numbers that came from different settings. BenchKit does the same steps the same way every time, records temperatures and hardware errors while it runs, and keeps every result so you can compare before and after.

## 60-second quick start

1. Download `BenchKit-2.0.0.zip` and `BenchKit-2.0.0.zip.sha256` from the [Releases page](https://github.com/jhawk2k26/BenchKit/releases).
2. Optional: check the download. In PowerShell, `(Get-FileHash .\BenchKit-2.0.0.zip -Algorithm SHA256).Hash` must match the text in the `.sha256` file.
3. Right-click the zip > **Properties** > tick **Unblock** > OK. Then extract it anywhere, for example `C:\BenchKit`.
4. Double-click **`BenchKit.cmd`**. Allow the one admin prompt. You need admin for CPU temperatures, tweaks and the restore point. If you decline, the window opens without admin.
5. **Tools** tab: the recommended tools are already ticked. Click **Install checked**.
6. **Run** tab: pick **Quick** (about 10 minutes) and click **Start run**. Save your work in other programs first.
7. The HTML report opens when the run ends. The **Report** tab keeps every run.

From a git clone it works the same way: double-click `BenchKit.cmd`, or run `.\BenchKit.ps1` in PowerShell.

![The Tools tab](docs/images/tools-tab.png)

## Requirements

- Windows 10 or 11, x64.
- Windows PowerShell 5.1, which comes with Windows. PowerShell 7 also works for the console commands. `BenchKit.cmd` and the admin restart always use Windows PowerShell, because the sensor library (LibreHardwareMonitor) only loads there.
- winget (App Installer) for most tools. It comes with current Windows 10 and 11.
- Internet access to download the tools. Cinebench is about 2.6 GB, and the GPU recipe downloads about 900 MB of Blender the first time.
- Your own Windows license. BenchKit distributes no Windows images.

## What it does

| Step | Where | Details |
|---|---|---|
| Detect | window header, `.\BenchKit.ps1 class` | CPU (vendor, generation, P/E cores, X3D single or dual CCD), desktop or laptop, GPU. Picks a hardware class from `data/profiles/`: current and previous AMD and Intel desktop generations, a generic laptop class, and a GenericSafe fallback. |
| Install tools | Tools tab, `install` | Each tool is optional. Tools already installed are found and skipped. Tools come from winget or the publisher's own download, and BenchKit never ships their files. See [docs/detect-install.md](docs/detect-install.md). |
| Tweaks | Tweaks tab, `tweaks` / `apply` / `undo` | A small reversible set: power plan, Game DVR background capture off, no sleep and no display-off during a run. Listed before anything changes, with a restore point first. See below. |
| Background apps | Background tab, `apps` | Finds the apps running behind the benchmark and shows how much load each adds. Closes the ones you pick and brings them back afterwards. See below. |
| Run | Run tab, `run` | A recipe: an ordered list of tool steps with pass rules. Records peak temperatures, throttling and WHEA hardware errors. See [docs/run-report.md](docs/run-report.md). |
| Report | Report tab, `results`, `report`, `compare`, `typical` | `results/<time>.json` and a self-contained HTML report, with notes and a before/after compare. Also shows your score against typical results for your class. |
| Share (opt-in) | Share tab, `share` | Sends the anonymized JSON, which you see in full first. Nothing is sent otherwise. See below. |

### Recipes

| Recipe | Steps | Time |
|---|---|---|
| Quick | idle 30 s, Cinebench 2026 multi-thread (one pass), y-cruncher 1b, 5 min y-cruncher stress | about 10 min |
| Standard | idle 60 s, Cinebench single and 10-minute multi, y-cruncher 2.5b, 30 min stress | about 1 h |
| Overnight | as Standard with a 30-minute Cinebench loop and 6 h stress | about 7 h |
| GPU | idle 30 s, FurMark 2 1080p benchmark, Blender Benchmark (monster, junkshop, classroom), 10 min FurMark stress | about 15 min plus first-run downloads |
| GPU soak | FurMark 2 1440p benchmark, 60 min FurMark stress at 1440p | about 70 min |

A run **fails** when any step fails, Windows logs any WHEA hardware error, or a profile's temperature limit is exceeded. It is **Incomplete** when a tool is missing, a score could not be read or the System log could not be read. A run that dies with the PC (a crash or power loss during a stress test) is saved as Fail on the next start.

### Tweaks and undo

| Tweak | When | What |
|---|---|---|
| `power-plan-high` | Intel desktop classes, kept | Active plan to High performance. Left alone if your plan already has High performance's personality, as Ultimate Performance does. |
| `power-plan-balanced` | AMD classes, kept | Active plan to Balanced, as AMD recommends for Ryzen. |
| `game-dvr-capture-off` | desktop classes except dual-CCD X3D, kept | Turns off Game DVR background recording (two HKCU values). Game Bar and Game Mode are never touched. |
| `no-sleep-during-run`, `no-display-off-during-run` | every class, during a run only | AC sleep and display timeouts set to never, put back when the run ends. |

- Before anything changes, BenchKit lists every tweak with its current and target value and asks once. `-WhatIf` lists them and stops.
- It creates a restore point first and turns on System Protection for the system drive if it is off. If the restore point fails, nothing is applied.
- The old value is saved in `state/tweaks.json` before each change, so **Undo** (Tweaks tab, or `.\BenchKit.ps1 undo`) works after a crash or reboot too. Run-only tweaks are undone automatically, even when a run is stopped.
- Dual-CCD X3D classes get no registry tweaks at all. Xbox Game Bar and Game Mode stay on, because AMD's core parking depends on them.

More in [docs/tweaks.md](docs/tweaks.md).

### Background apps

Scan lists the processes in your session that are not part of Windows: tray apps, startup apps, and anything else using real load. It samples CPU, RAM, disk and GPU load for about 5 seconds and groups the apps by impact. **Close** asks each app to exit the polite way. **Kill** is a separate, explicit choice that warns about unsaved work. Before closing anything, BenchKit saves each app's command line, so it can start them again after the run (as you, not as admin), even if BenchKit crashed in between.

BenchKit never lists or closes Windows itself, services, security software, driver or audio helpers, its own tools, or Xbox Game Bar. Nothing is disabled, uninstalled or removed from startup. Details and known limits are in [docs/background.md](docs/background.md).

### Your score vs typical

The Report tab, the HTML report and `.\BenchKit.ps1 typical -Path <result>` put each score next to the public baseline for your hardware class, recipe and step. The baseline is the median and middle half (25th to 75th percentile) of shared, reviewed results. Each score gets a verdict (Better than typical, Typical, Worse than typical) and the quarter it falls in. The comparison follows each metric's direction: Cinebench points are better when higher, y-cruncher seconds when lower. A group appears only once it has at least 5 results, so expect "No data" while the dataset is young.

The baselines are one public file, `https://jhawk2k26.github.io/BenchKit/baselines.json`, downloaded with a plain GET at most once a day and cached in `state/baselines.json`. The GET sends nothing about you or your results. Like any web request, it reaches GitHub Pages from your IP address. If the download fails, BenchKit uses the cached copy. With no copy it says "No data", and the run and the window carry on. See [docs/typical.md](docs/typical.md).

![The Report tab with the vs typical section](docs/images/report-tab.png)

## Sharing and privacy

Sharing is off until you press **Share**, and before that you see the exact JSON that would be sent. You need no account. After a run BenchKit asks once whether to share, and you can turn that question off.

**What is sent:** BenchKit version, the run date (UTC day only), status, recipe and hardware class, CPU and GPU model names, core and thread counts, X3D layout, desktop or laptop, and for each step the tool, short settings, status, score, duration and peak temperatures. Also the WHEA error count, the ids of the tweaks applied, and how many background apps were closed, with the session load before and after.

**What is never sent:** your notes, file paths, user or PC name, serial numbers, MAC or IP addresses, product keys, background app names, error text, or the time of day. A final check refuses to send anything that looks like one of these.

**Where it goes:** a Cloudflare Worker run by the maintainer (`data/config.json`). It keeps the JSON and nothing else: no IP address, no account. The maintainer reviews every result before it joins the public dataset in this repository and the baselines above. A result that cannot be sent waits in `outbox/` and is retried on the next run. The client is described in [docs/share.md](docs/share.md), the server in [docs/share-server.md](docs/share-server.md).

## Safety

- **Stress tests can crash an unstable system, overheat it or lose unsaved data.** Save your work, close what matters, and watch temperatures. A crash during a stress test is a result: it means the system is not stable.
- BenchKit changes no BIOS, voltage, clock or fan settings and installs no drivers. MSI Afterburner, which it can install, can change clocks: what you do with it is on you.
- Every change to the system is listed first, supports `-WhatIf`, and can be undone. Undo also works after a crash or reboot.
- BenchKit stops no services, removes no apps and touches no security software.

## Uninstall

1. Undo any tweaks still in place: Tweaks tab > **Undo everything**, or `.\BenchKit.ps1 undo`.
2. Bring back closed apps if any are left: Background tab > **Restore closed apps**, or `.\BenchKit.ps1 restore-apps`.
3. Remove the tools you no longer want with **Settings > Apps** or `winget uninstall --id <id>`. The ids are in `data/tools.json`. Tools downloaded from a publisher URL live in BenchKit's `tools\` folder.
4. Delete the BenchKit folder. Your results are in its `results\` folder: keep a copy first if you want them. BenchKit keeps all of its own files (results, undo store, settings, cache, downloaded tools) inside that folder. Outside it there are only the winget installs, the restore point, and the tweaks you undid in step 1.

## Troubleshooting

| Problem | Fix |
|---|---|
| "Windows protected your PC" or a security warning when opening `BenchKit.cmd` | The zip was not unblocked before extracting. Unblock it and extract again, or run `Get-ChildItem C:\BenchKit -Recurse \| Unblock-File`. |
| No CPU temperatures in the report | Run elevated (accept the admin prompt), and install LibreHardwareMonitor on the Tools tab. Some CPUs and boards expose no temperature to it. |
| A score shows `Unknown` | BenchKit could not read the tool's output. The raw text is in `results\<time>\<step>.out.txt`. Please open an issue with it. |
| winget fails with `0x8A15007D` | Use BenchKit elevated: it then installs portable tools in machine scope, which winget requires from an admin window. |
| A step is Skipped | Its tool is not installed. Install it on the Tools tab, or with `.\BenchKit.ps1 install -Id <id>`. |
| Share says it is queued | The server did not answer. The result waits in `outbox\` and is retried at the start of the next run, or click **Send outbox now**. |
| "vs typical" says No data | Your class has fewer than 5 shared results for that step, or you are offline and have no cached copy. |
| Started from PowerShell 7 and modules fail to load | Use `BenchKit.cmd`. It starts Windows PowerShell with a clean module path. |

## Command line

Everything in the window is also a console command. `.\BenchKit.ps1 help` lists them all.

```powershell
.\BenchKit.ps1 tools                          # what is installed
.\BenchKit.ps1 install -Recommended -WhatIf   # what would be installed
.\BenchKit.ps1 run -Recipe quick -OpenReport  # run a recipe
.\BenchKit.ps1 results -Last 5
.\BenchKit.ps1 typical -Path .\results\<time>.json
.\BenchKit.ps1 share-json -Path .\results\<time>.json   # the exact JSON Share would send
```

The module is `src\BenchKit`. `Import-Module .\src\BenchKit\BenchKit.psd1` gives you the same commands (`Get-Command -Module BenchKit`).

## FAQ

**Does it overclock or undervolt?** No. It measures. Use your BIOS or vendor tools to change settings, then run the same recipe again and compare.

**Why winget and publisher downloads instead of bundling the tools?** Their licenses mostly forbid redistribution, and you get the publisher's current, signed build. The y-cruncher, FurMark and Blender downloads are pinned to a version and checked against a SHA-256 hash. Maxon publishes no hash for Cinebench.

**Can I use it at work or for paid testing?** BenchKit itself is MIT. Several tools are not free for commercial use (see the table below): check each license.

**Does it need the internet during a run?** No. It only needs the internet to install tools, to download baselines, and to share.

**Does it phone home?** No. The only network traffic is tool downloads, the once-a-day baselines download, and the Share you press.

**Why does the window ask for admin?** Temperatures (LibreHardwareMonitor's driver), tweaks and the restore point need it. One prompt up front keeps every job in one process, so Stop always works. `.\BenchKit.ps1 gui -NoElevate` never asks.

**What does "class" mean?** A hardware family, such as `amd-zen5-x3d-dual` or `intel-raptor-lake`, not your exact model. Baselines are grouped by class, recipe and step.

## Third-party tools

BenchKit downloads these at your request, from their publishers, under their own licenses. It does not bundle or mirror them.

| Tool | Source | License | Commercial use |
|---|---|---|---|
| OCCT Personal | winget `OCBase.OCCT.Personal` | Proprietary, free Personal edition | No (personal edition) |
| HWiNFO | winget `REALiX.HWiNFO` | Proprietary, free for personal, non-commercial use | No (free edition) |
| MSI Afterburner | winget `Guru3D.Afterburner` | Freeware | Check with the publisher |
| RivaTuner Statistics Server | winget `Guru3D.RTSS` | Freeware | Check with the publisher |
| CPU-Z | winget `CPUID.CPU-Z` | Freeware | Check with the publisher |
| GPU-Z | winget `TechPowerUp.GPU-Z` | Freeware | Check with the publisher |
| LibreHardwareMonitor | winget `LibreHardwareMonitor.LibreHardwareMonitor` | MPL-2.0 | Yes |
| CrystalDiskMark, CrystalDiskInfo | winget `CrystalDewWorld.*` | MIT | Yes |
| FurMark 2 | geeks3d.com / gpumagick.com download, pinned and hashed | Proprietary EULA | No |
| Blender Benchmark (CLI) | Blender mirror, pinned and hashed. It downloads Blender (GPL-3.0) and its scenes | Free | Not verified |
| Cinebench 2026 | maxon.net download | Proprietary, free | Check with Maxon |
| y-cruncher | official GitHub release, pinned and hashed | Freeware | Contact the author |
| 3DMark | detected only, never installed | Proprietary (UL EULA) | No |

## Disclaimers

- Use at your own risk. BenchKit is provided "as is", with no warranty of any kind (MIT License, see [LICENSE](LICENSE)).
- Stress tests can crash an unstable system, overheat it or lose unsaved data. Save your work and watch temperatures.
- BenchKit changes no BIOS, voltage or clock settings. MSI Afterburner can: what you do with it is on you.
- BenchKit is not affiliated with Maxon, OCBase, MSI, Guru3D, REALiX, CPUID, TechPowerUp, Crystal Dew World, Geeks3D, the Blender Foundation, UL, Microsoft or any other publisher. Trademarks belong to their owners.
- Third-party tools are downloaded from their publishers under their own licenses. Several, including HWiNFO free and OCCT Personal, are for personal, non-commercial use only.
- No Windows images are distributed. You need your own Windows license.
- Nothing is uploaded unless you press Share, and you see exactly what is sent first. Shared results go to a server run by the maintainer, which keeps that JSON and nothing else: no IP address, no account. Accepted results become part of a public dataset.

## More

- Docs: [docs/](docs/README.md)
- Changes: [CHANGELOG.md](CHANGELOG.md)
- Contributing: [CONTRIBUTING.md](CONTRIBUTING.md)
- Security issues: [SECURITY.md](SECURITY.md)
- License: MIT, Copyright (c) 2026 JHawk2k26, owner of WebPCDesigns
