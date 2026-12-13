# Detect and install (Phase 1)

```powershell
Import-Module .\src\BenchKit\BenchKit.psd1
Get-BenchKitHardware                 # CPU, P/E cores, L3 domains, X3D layout, form factor, GPU
Get-BenchKitClass                    # first matching data/profiles class (generic-safe if none)
Get-BenchKitTool | Format-Table Id, Name, Installed, Recommended, CommercialUse
Install-BenchKitTool -Recommended -WhatIf
Install-BenchKitTool -Id cinebench, ycruncher
```

- winget tools install with `--exact --source winget --silent --accept-package-agreements --accept-source-agreements --disable-interactivity`. Some installers still raise a UAC prompt.
- url tools download from the publisher into `tools/<id>/` (gitignored). y-cruncher is pinned to a release and checked against GitHub's published SHA256. Maxon publishes no hash for Cinebench, so it is not verified (about 2.6 GB).
- detect tools (3DMark) are only found, never installed.
- Already installed tools are skipped. `-Force` re-downloads url tools.
- Hybrid P/E counts and L3 domains come from `GetSystemCpuSetInformation`. A dual-CCD X3D part is one with two L3 domains (or more than 8 cores if the API fails).

Run elevated, BenchKit passes `--scope machine` to winget, because winget refuses to install portable packages (LibreHardwareMonitor, OCCT, FurMark's zip build) in user scope from an admin window (error 0x8A15007D). Portable tools then land in `%ProgramFiles%\WinGet\Packages` instead of `%LOCALAPPDATA%\Microsoft\WinGet\Packages`; the sensor code looks in both.
