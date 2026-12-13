function Get-BenchKitBackgroundApp {
    <#
    .SYNOPSIS
    Lists the apps running behind a benchmark, with their load and impact (High, Medium,
    Low). -Closed lists the apps BenchKit closed and has not restored yet.

    .DESCRIPTION
    Only processes in your own session that are not part of Windows. Each app is tagged
    Tray (it has a tray icon entry in HKCU\Control Panel\NotifyIconSettings), Startup (Run
    keys, Startup folder or a logon scheduled task) or Other (any other app above the load
    threshold in data/background.json). Load is sampled for about 5 s: CPU % of all cores,
    RAM, disk I/O rate, and GPU % where the GPU Engine counter exists (blank otherwise).
    Five seconds is a snapshot, so the impact is a guide, not a verdict.

    Never listed: Windows, security software, driver and audio helpers, BenchKit and its
    tools, LibreHardwareMonitor, and Xbox Game Bar on dual-CCD X3D CPUs. Windows' own work
    (Update, Search indexer, a Defender scan) shows up as a warning and is never stopped.
    The tray list is undocumented and keeps apps that once had an icon: expect misses.

    .EXAMPLE
    Get-BenchKitBackgroundApp | Format-Table Impact, Name, Source, CpuPct, RamMB, DiskMBps, GpuPct

    .EXAMPLE
    Get-BenchKitBackgroundApp -Closed
    #>
    [CmdletBinding(DefaultParameterSetName = 'Scan')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(ParameterSetName = 'Scan')]
        [string[]]$Id,

        # Seconds to sample load; data/background.json sets the default (5).
        [Parameter(ParameterSetName = 'Scan')]
        [ValidateRange(1, 60)]
        [int]$SampleSec,

        # Skip the load sample: Tray and Startup apps only, impact Unknown.
        [Parameter(ParameterSetName = 'Scan')]
        [switch]$NoSample,

        [Parameter(ParameterSetName = 'Scan')]
        [object]$Class,

        [Parameter(Mandatory, ParameterSetName = 'Closed')]
        [switch]$Closed
    )

    if ($Closed) {
        $entries = @(Read-BenchKitBackgroundStore)
        if (-not $entries) { return }
        $running = @((Get-BenchKitProcessSnapshot).Processes | Where-Object { $_.Path } | ForEach-Object { $_.Path })
        foreach ($e in $entries) {
            [pscustomobject][ordered]@{
                Id = $e.id; Name = $e.name; Path = $e.path; ClosedAt = $e.closedAt; Method = $e.method
                Running = [bool]($running | Where-Object { $_ -eq $e.path } | Select-Object -First 1)
            }
        }
        return
    }

    if (-not $Class) {
        try { $Class = Get-BenchKitClass } catch { Write-Verbose "No hardware class: $($_.Exception.Message)" }
    }
    $sample = if ($PSBoundParameters.ContainsKey('SampleSec')) { $SampleSec } else { -1 }
    $scan = Measure-BenchKitBackground -Class $Class -SampleSec $sample -NoSample:$NoSample
    foreach ($w in $scan.Busy) { Write-Warning $w }
    if (-not $NoSample -and -not $scan.GpuAvailable) { Write-Verbose 'Per-process GPU use is not readable on this PC (GPU Engine counter missing or localized): GpuPct is blank.' }
    Write-Verbose ('User session load: {0}% CPU, {1} MB RAM.' -f $scan.Session.cpuPct, $scan.Session.ramMB)
    $scan.Apps | Where-Object { -not $Id -or $Id -contains $_.Id }
}
