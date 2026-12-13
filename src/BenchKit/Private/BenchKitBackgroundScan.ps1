# The background-app scan: which apps run in the user's session that are not Windows,
# not protected and not BenchKit's own, where they came from (Tray, Startup, Other) and
# how much they load the PC. Pure logic over the inputs in BenchKitBackgroundSource.ps1.

function Get-BenchKitBackgroundConfig {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    Read-BenchKitData -RelativePath 'background.json'
}

function Test-BenchKitOverThreshold {
    # True when any measured value reaches its threshold. A $null value (not measured) never does.
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][object]$App, [Parameter(Mandatory)][object]$Threshold)

    foreach ($k in 'cpuPct', 'ramMB', 'diskMBps', 'gpuPct') {
        $limit = Get-BenchKitValue $Threshold $k $null
        $field = @{ cpuPct = 'CpuPct'; ramMB = 'RamMB'; diskMBps = 'DiskMBps'; gpuPct = 'GpuPct' }[$k]
        $v = $App.$field
        if ($null -ne $limit -and $null -ne $v -and [double]$v -ge [double]$limit) { return $true }
    }
    $false
}

function Test-BenchKitProtectedProcess {
    <#
    .SYNOPSIS
    True for anything BenchKit must never list or close: Windows, security software,
    drivers and audio helpers, BenchKit and its tools, Game Bar on dual-CCD X3D (rule 7).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][object]$Process,
        [Parameter(Mandatory)][object]$Config,
        [string[]]$SecurityPath = @(),
        [switch]$DualX3D
    )

    $path = [string]$Process.Path
    if (-not $path) { return $true }
    $never = $Config.neverTouch
    $names = @($never.names)
    $patterns = @($never.pathPatterns)
    if ($DualX3D) { $names += @($never.x3dDualNames); $patterns += @($never.x3dDualPathPatterns) }
    if ($names | Where-Object { $_ -eq $Process.Name }) { return $true }
    foreach ($p in $patterns) { if ($path -match $p) { return $true } }
    $under = { param($dir) $dir -and $path.StartsWith($dir.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase) }
    if ((& $under $env:SystemRoot) -or (& $under (Get-BenchKitRoot))) { return $true }
    foreach ($d in $SecurityPath) { if (& $under $d) { return $true } }
    $false
}

function Measure-BenchKitBackground {
    <#
    .SYNOPSIS
    Scans and samples. Returns Apps (sorted High to Low), Session (cpuPct and ramMB of the
    whole user session), Busy (read-only notes about Windows' own work) and GpuAvailable.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [object]$Class,
        [int]$SampleSec = -1,
        [switch]$NoSample,
        [switch]$AllOther
    )

    $cfg = Get-BenchKitBackgroundConfig
    if ($SampleSec -lt 0) { $SampleSec = [int]$cfg.sampleSec }
    $a = Get-BenchKitProcessSnapshot
    $gpu = @{ Available = $false; ByPid = @{} }
    $b = $a
    if (-not $NoSample) {
        $gpu = Get-BenchKitGpuLoad -Seconds $SampleSec
        $b = Get-BenchKitProcessSnapshot
    }
    $elapsed = [double]($b.Taken - $a.Taken).Ticks
    $logical = [math]::Max(1, [Environment]::ProcessorCount)
    $before = @{}
    foreach ($p in $a.Processes) { $before[$p.ProcessId] = $p }

    $byId = @{}
    foreach ($p in $b.Processes) { $byId[$p.ProcessId] = $p }
    $session = if ($byId.ContainsKey($PID)) { $byId[$PID].SessionId } else { (Get-Process -Id $PID).SessionId }
    # BenchKit's own process and everything that started it (terminal, cmd, launcher).
    $mine = @{}
    $cur = $PID
    while ($byId.ContainsKey($cur) -and -not $mine.ContainsKey($cur)) { $mine[$cur] = $true; $cur = $byId[$cur].ParentProcessId }

    $rows = foreach ($p in $b.Processes) {
        $old = if ($before.ContainsKey($p.ProcessId) -and $before[$p.ProcessId].Name -eq $p.Name) { $before[$p.ProcessId] } else { $null }
        $cpu = 0.0; $io = 0.0
        if ($old -and $elapsed -gt 0) {
            $cpu = [math]::Max(0, ($p.CpuTime - $old.CpuTime) / ($elapsed * $logical) * 100)
            $io = [math]::Max(0, ($p.IoBytes - $old.IoBytes) / ($elapsed / 1e7) / 1MB)
        }
        $g = if ($gpu.Available) { $(if ($gpu.ByPid.ContainsKey($p.ProcessId)) { [double]$gpu.ByPid[$p.ProcessId] } else { 0.0 }) } else { $null }
        [pscustomobject]@{ P = $p; Cpu = $cpu; Io = $io; Gpu = $g }
    }
    $rows = @($rows)
    $inSession = @($rows | Where-Object { $_.P.SessionId -eq $session })
    $sessionLoad = [pscustomobject][ordered]@{
        cpuPct = [math]::Round(($inSession | Measure-Object -Property Cpu -Sum).Sum, 1)
        ramMB  = [math]::Round((($inSession | ForEach-Object { $_.P.WorkingSet } | Measure-Object -Sum).Sum) / 1MB)
    }

    $busy = @()
    if (-not $NoSample) {
        $busy = @($rows | Where-Object { $cfg.windowsBusy.names.PSObject.Properties[$_.P.Name] -and $_.Cpu -ge [double]$cfg.windowsBusy.cpuPct } |
                ForEach-Object { 'Windows is busy: {0} ({1}, {2:N1}% CPU). BenchKit never stops this; wait for it or expect lower scores.' -f $cfg.windowsBusy.names.($_.P.Name), $_.P.Name, $_.Cpu } | Select-Object -Unique)
    }

    $dual = [bool]($Class -and (Get-BenchKitValue (Get-BenchKitValue $Class 'Hardware' $null) 'X3D' '') -eq 'dual')
    $security = @(Get-BenchKitSecurityPath)
    # Whatever app hosts BenchKit (a terminal, an editor) is off limits as a whole, all its processes.
    $hostPaths = @($mine.Keys | ForEach-Object { $byId[$_].Path } | Where-Object { $_ })
    $candidates = @($inSession | Where-Object { -not $mine.ContainsKey($_.P.ProcessId) -and $hostPaths -notcontains $_.P.Path -and -not (Test-BenchKitProtectedProcess -Process $_.P -Config $cfg -SecurityPath $security -DualX3D:$dual) })
    $tray = @(Get-BenchKitTrayPath)
    $startup = @(Get-BenchKitStartupCommand)
    $selfRestart = @($cfg.selfRestarting)

    $apps = New-Object -TypeName System.Collections.Generic.List[object]
    $usedIds = @{}
    foreach ($group in @($candidates | Group-Object -Property { $_.P.Path.ToLowerInvariant() })) {
        $members = @($group.Group)
        $path = $members[0].P.Path
        $file = [IO.Path]::GetFileName($path)
        $pids = @($members | ForEach-Object { $_.P.ProcessId })
        $root = @($members | Where-Object { $pids -notcontains $_.P.ParentProcessId } | Select-Object -First 1)
        if (-not $root) { $root = @($members[0]) }
        $sources = @()
        if ($tray | Where-Object { $_ -eq $path }) { $sources += 'Tray' }
        $nameRx = '(^|[\\/"\s])' + [regex]::Escape($file) + '($|["\s])'
        if ($startup | Where-Object { $_ -match $nameRx }) { $sources += 'Startup' }
        if (-not $sources) { $sources = @('Other') }
        $gpuSum = if ($gpu.Available) { [math]::Round(($members | Measure-Object -Property Gpu -Sum).Sum, 1) } else { $null }
        $app = [pscustomobject][ordered]@{
            Id = ''; Name = (Get-BenchKitAppDescription -Path $path); FileName = $file; Path = $path
            Source = ($sources -join ', '); Impact = 'Low'
            CpuPct = [math]::Round(($members | Measure-Object -Property Cpu -Sum).Sum, 1)
            RamMB = [math]::Round((($members | ForEach-Object { $_.P.WorkingSet } | Measure-Object -Sum).Sum) / 1MB)
            DiskMBps = [math]::Round(($members | Measure-Object -Property Io -Sum).Sum, 1)
            GpuPct = $gpuSum; Processes = $pids.Count; ProcessIds = $pids; CommandLine = $root[0].P.CommandLine
            ExitCommand = [string](Get-BenchKitValue $cfg.exitCommands $file '')
            SelfRestarting = [bool]($selfRestart | Where-Object { $_ -eq $file }); Suggested = $false; Note = ''
        }
        # Other apps are listed only above the load threshold; a quick lookup (-AllOther) takes them all.
        if ($sources -contains 'Other' -and -not $AllOther) {
            if ($NoSample -or -not (Test-BenchKitOverThreshold -App $app -Threshold $cfg.thresholds.listOther)) { continue }
        }
        if (-not (Test-BenchKitProcessOwner -ProcessId $root[0].P.ProcessId)) { continue }
        if (-not $NoSample) {
            $app.Impact = if (Test-BenchKitOverThreshold -App $app -Threshold $cfg.thresholds.high) { 'High' } elseif (Test-BenchKitOverThreshold -App $app -Threshold $cfg.thresholds.medium) { 'Medium' } else { 'Low' }
        }
        else { $app.Impact = 'Unknown' }
        $app.Suggested = $app.Impact -in 'High', 'Medium'
        if ($app.SelfRestarting) { $app.Note = 'Restarted by its own service: expect it back.' }
        $id = [IO.Path]::GetFileNameWithoutExtension($file).ToLowerInvariant() -replace '[^a-z0-9._-]', '-'
        $n = 2
        $base = $id
        while ($usedIds.ContainsKey($id)) { $id = '{0}-{1}' -f $base, $n; $n++ }
        $usedIds[$id] = $true
        $app.Id = $id
        $apps.Add($app)
    }
    $rank = @{ High = 0; Medium = 1; Low = 2; Unknown = 3 }
    [pscustomobject]@{
        Apps         = @($apps | Sort-Object -Property @{ Expression = { $rank[$_.Impact] } }, @{ Expression = { $_.CpuPct }; Descending = $true }, Name)
        Session      = $sessionLoad
        Busy         = $busy
        GpuAvailable = [bool]$gpu.Available
    }
}
