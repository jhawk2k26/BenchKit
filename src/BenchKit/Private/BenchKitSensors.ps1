# Sensor capture for a run: peak CPU and GPU temperature from LibreHardwareMonitor's
# library (when installed), plus Windows' "% Performance Limit" counter as a
# throttling hint. Everything degrades to "not recorded" rather than failing a run.

function Find-BenchKitLhmLibrary {
    <#
    .SYNOPSIS
    Path of LibreHardwareMonitorLib.dll from a winget or Program Files install, or $null.
    winget puts portable packages (LHM is a zip/portable package) in
    %LOCALAPPDATA%\Microsoft\WinGet\Packages for user scope and %ProgramFiles%\WinGet\Packages
    for machine scope (winget-cli Runtime.cpp, PortablePackageUserRoot/MachineRoot).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $roots = @()
    if ($env:LOCALAPPDATA) { $roots += Join-Path -Path $env:LOCALAPPDATA -ChildPath 'Microsoft\WinGet\Packages' }
    foreach ($pf in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) { if ($pf) { $roots += Join-Path -Path $pf -ChildPath 'WinGet\Packages' } }
    foreach ($pf in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) { if ($pf) { $roots += Join-Path -Path $pf -ChildPath 'LibreHardwareMonitor' } }
    foreach ($root in $roots) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        $dirs = if ($root -like '*WinGet\Packages') { @(Get-ChildItem -LiteralPath $root -Directory -Filter 'LibreHardwareMonitor*' -ErrorAction SilentlyContinue) } else { @(Get-Item -LiteralPath $root) }
        foreach ($d in $dirs) {
            $dll = Get-ChildItem -LiteralPath $d.FullName -Filter 'LibreHardwareMonitorLib.dll' -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($dll) { return $dll.FullName }
        }
    }
    $null
}

function Open-BenchKitSensor {
    <#
    .SYNOPSIS
    Starts a sensor session. Never throws; problems go into Warnings.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([string]$LibraryPath)

    $session = [pscustomobject]@{
        Source          = 'none'
        Computer        = $null
        LastRead        = [datetime]::MinValue
        IntervalSec     = 5
        Samples         = 0
        PeakCpuTempC    = $null
        PeakGpuTempC    = $null
        Gpu             = (Get-BenchKitBlankGpuReading)
        MinPerfLimitPct = $null
        Warnings        = New-Object -TypeName System.Collections.Generic.List[string]
    }
    if (-not $LibraryPath) { $LibraryPath = Find-BenchKitLhmLibrary }
    if (-not $LibraryPath) {
        $session.Warnings.Add('LibreHardwareMonitor not found, so no temperatures were recorded. Install it with: Install-BenchKitTool -Id lhm')
    }
    else {
        try {
            Add-Type -Path $LibraryPath -ErrorAction Stop
            $computer = New-Object -TypeName LibreHardwareMonitor.Hardware.Computer
            $computer.IsCpuEnabled = $true
            $computer.IsGpuEnabled = $true
            $computer.Open()
            $session.Computer = $computer
            $session.Source = 'LibreHardwareMonitor'
        }
        catch {
            # Seen for real on 2026-12-12: the library in LHM's winget package targets .NET
            # Framework. It works in Windows PowerShell 5.1 (peak temps recorded) and fails in
            # pwsh 7 with "Method not found: ... Mutex..ctor(...MutexSecurity)".
            $hint = if ($PSVersionTable.PSEdition -eq 'Core') { ' LibreHardwareMonitor''s library is built for Windows PowerShell; start BenchKit with BenchKit.cmd (or powershell.exe) to record temperatures.' } else { '' }
            $session.Warnings.Add("LibreHardwareMonitor could not be loaded: $($_.Exception.Message)$hint")
        }
        if (-not (Test-BenchKitAdmin)) { $session.Warnings.Add('Not elevated: LibreHardwareMonitor usually cannot read CPU temperatures without admin rights.') }
    }
    $session
}

function Get-BenchKitSensorSample {
    <#
    .SYNOPSIS
    One reading: hottest CPU and GPU temperature (C) and the % Performance Limit counter.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowNull()][object]$Computer)

    $cpu = $null
    $gpu = $null
    $gpuDetail = $null
    if ($Computer) {
        foreach ($hw in @($Computer.Hardware)) {
            try {
                $hw.Update()
                foreach ($sub in @($hw.SubHardware)) { $sub.Update() }
                $sensors = @($hw.Sensors) + @($hw.SubHardware | ForEach-Object { $_.Sensors })
                if ("$($hw.HardwareType)" -like 'Gpu*' -and -not $gpuDetail) { $gpuDetail = ConvertTo-BenchKitGpuReading -Sensor $sensors }
                # "Distance to TjMax" and limits are Temperature-typed but are not temperatures.
                $temps = @($sensors | Where-Object { "$($_.SensorType)" -eq 'Temperature' -and $_.Name -notmatch 'Distance|Limit|Resolution|Warning|Critical' -and $null -ne $_.Value } |
                        ForEach-Object { [double]$_.Value } | Where-Object { $_ -gt 0 -and $_ -lt 150 })
                if (-not $temps) { continue }
                $max = ($temps | Measure-Object -Maximum).Maximum
                $type = "$($hw.HardwareType)"
                if ($type -eq 'Cpu') { if ($null -eq $cpu -or $max -gt $cpu) { $cpu = $max } }
                elseif ($type -like 'Gpu*') { if ($null -eq $gpu -or $max -gt $gpu) { $gpu = $max } }
            }
            catch { Write-Verbose "Sensor read failed for $($hw.Name): $($_.Exception.Message)" }
        }
    }
    $perf = $null
    try {
        $counter = Get-CimInstance -ClassName Win32_PerfFormattedData_Counters_ProcessorInformation -Filter "Name='_Total'" -ErrorAction Stop
        if ($counter -and $counter.PSObject.Properties['PercentPerformanceLimit']) { $perf = [double]$counter.PercentPerformanceLimit }
    }
    catch { Write-Verbose "Performance limit counter unavailable: $($_.Exception.Message)" }
    [pscustomobject]@{ CpuTempC = $cpu; GpuTempC = $gpu; Gpu = $gpuDetail; PerfLimitPct = $perf }
}

function Add-BenchKitSensorSample {
    # Folds one sample into the session's peaks (pure; tested directly).
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Session,
        [Parameter(Mandatory)][object]$Sample
    )

    $Session.Samples++
    if ($null -ne $Sample.CpuTempC -and ($null -eq $Session.PeakCpuTempC -or $Sample.CpuTempC -gt $Session.PeakCpuTempC)) { $Session.PeakCpuTempC = [math]::Round([double]$Sample.CpuTempC, 1) }
    if ($null -ne $Sample.GpuTempC -and ($null -eq $Session.PeakGpuTempC -or $Sample.GpuTempC -gt $Session.PeakGpuTempC)) { $Session.PeakGpuTempC = [math]::Round([double]$Sample.GpuTempC, 1) }
    $gpuReading = Get-BenchKitValue $Sample 'Gpu' $null
    if ($gpuReading -and $Session.PSObject.Properties['Gpu']) { Add-BenchKitGpuReading -Peak $Session.Gpu -Reading $gpuReading }
    if ($null -ne $Sample.PerfLimitPct -and ($null -eq $Session.MinPerfLimitPct -or $Sample.PerfLimitPct -lt $Session.MinPerfLimitPct)) { $Session.MinPerfLimitPct = [double]$Sample.PerfLimitPct }
    # Peaks of the current step, once Enter-BenchKitSensorStep has marked one.
    if ($Session.PSObject.Properties['StepPeakCpuTempC']) {
        if ($null -ne $Sample.CpuTempC -and ($null -eq $Session.StepPeakCpuTempC -or $Sample.CpuTempC -gt $Session.StepPeakCpuTempC)) { $Session.StepPeakCpuTempC = [math]::Round([double]$Sample.CpuTempC, 1) }
        if ($null -ne $Sample.GpuTempC -and ($null -eq $Session.StepPeakGpuTempC -or $Sample.GpuTempC -gt $Session.StepPeakGpuTempC)) { $Session.StepPeakGpuTempC = [math]::Round([double]$Sample.GpuTempC, 1) }
    }
}

function Enter-BenchKitSensorStep {
    # A step starts: its own peaks begin empty (the run-wide peaks carry on).
    [CmdletBinding()]
    param([AllowNull()][object]$Session)

    if (-not $Session) { return }
    foreach ($name in 'StepPeakCpuTempC', 'StepPeakGpuTempC') {
        if ($Session.PSObject.Properties[$name]) { $Session.$name = $null }
        else { $Session | Add-Member -NotePropertyName $name -NotePropertyValue $null }
    }
}

function Read-BenchKitSensor {
    <#
    .SYNOPSIS
    Takes a sample if IntervalSec has passed since the last one (or with -Force).
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][object]$Session,
        [switch]$Force
    )

    if (-not $Session) { return }
    $now = Get-Date
    if (-not $Force -and ($now - $Session.LastRead).TotalSeconds -lt $Session.IntervalSec) { return }
    $Session.LastRead = $now
    Add-BenchKitSensorSample -Session $Session -Sample (Get-BenchKitSensorSample -Computer $Session.Computer)
}

function Close-BenchKitSensor {
    [CmdletBinding()]
    param([AllowNull()][object]$Session)

    if ($Session -and $Session.Computer) {
        try { $Session.Computer.Close() } catch { Write-Verbose "Sensor close failed: $($_.Exception.Message)" }
        $Session.Computer = $null
    }
}

# GPU detail. LibreHardwareMonitor names NVIDIA sensors "GPU Core", "GPU Hot Spot",
# "GPU Memory Junction" (temperatures), "GPU Package" (power), "GPU Core" (clock, load).
# AMD uses "GPU Core", "GPU Hot Spot", "GPU Memory" and "GPU Package"/"GPU Core" power.
# The first GPU LHM lists is the one recorded (the discrete card on a desktop).

function Get-BenchKitBlankGpuReading {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    [pscustomobject]@{ Name = $null; CoreTempC = $null; HotSpotC = $null; MemoryTempC = $null; PowerW = $null; CoreClockMHz = $null; LoadPct = $null }
}

function ConvertTo-BenchKitGpuReading {
    <#
    .SYNOPSIS
    Picks core, hot spot and memory temperature, board power, core clock and load out of
    one GPU's LHM sensors (pure; tested with fake sensors). Missing ones stay $null.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyCollection()][AllowNull()][object[]]$Sensor = @())

    $reading = Get-BenchKitBlankGpuReading
    $all = @($Sensor)
    $pick = {
        param([string]$Type, [string]$Pattern)
        $hit = @($all | Where-Object { $_ -and "$($_.SensorType)" -eq $Type -and $null -ne $_.Value -and "$($_.Name)" -match $Pattern } | Select-Object -First 1)
        if ($hit) { [math]::Round([double]$hit[0].Value, 1) } else { $null }
    }
    $reading.CoreTempC = & $pick 'Temperature' '^GPU Core$'
    $reading.HotSpotC = & $pick 'Temperature' 'Hot ?Spot'
    $reading.MemoryTempC = & $pick 'Temperature' '^GPU Memory'
    $reading.PowerW = & $pick 'Power' '^GPU (Package|Power|Board)'
    if ($null -eq $reading.PowerW) { $reading.PowerW = & $pick 'Power' '^GPU Core$' }
    $reading.CoreClockMHz = & $pick 'Clock' '^GPU Core$'
    $reading.LoadPct = & $pick 'Load' '^GPU Core$'
    $reading
}

function Add-BenchKitGpuReading {
    # Keeps the highest value of each GPU reading (pure; tested directly).
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Peak,
        [Parameter(Mandatory)][object]$Reading
    )

    foreach ($k in 'CoreTempC', 'HotSpotC', 'MemoryTempC', 'PowerW', 'CoreClockMHz', 'LoadPct') {
        $v = Get-BenchKitValue $Reading $k $null
        if ($null -ne $v -and ($null -eq $Peak.$k -or [double]$v -gt [double]$Peak.$k)) { $Peak.$k = [double]$v }
    }
}

function ConvertTo-BenchKitGpuSensorData {
    # The result JSON's sensors.gpu block, or $null when nothing about the GPU was read.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowNull()][object]$Peak)

    if (-not $Peak) { return $null }
    $keys = 'CoreTempC', 'HotSpotC', 'MemoryTempC', 'PowerW', 'CoreClockMHz', 'LoadPct'
    if (-not @($keys | Where-Object { $null -ne $Peak.$_ })) { return $null }
    [pscustomobject][ordered]@{
        peakCoreTempC    = $Peak.CoreTempC
        peakHotSpotC     = $Peak.HotSpotC
        peakMemoryTempC  = $Peak.MemoryTempC
        peakPowerW       = $Peak.PowerW
        peakCoreClockMHz = $Peak.CoreClockMHz
        peakLoadPct      = $Peak.LoadPct
    }
}
