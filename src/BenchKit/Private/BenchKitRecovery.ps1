# Runs that never finished. A run writes results/<stamp>/progress.json before it changes
# anything and after every step, and deletes it once the result is saved. A progress
# file left behind means the PC crashed, lost power, or BenchKit was killed (a closed
# console window skips every finally block). The next run, or the window opening,
# turns it into a result and undoes the run tweaks it left behind.

function Write-BenchKitRunProgress {
    # Writes the partial record: what ran so far, the step in progress and the peaks.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][datetime]$Started,
        [Parameter(Mandatory)][object]$Plan,
        [Parameter(Mandatory)][object]$Class,
        [AllowEmptyCollection()][object[]]$Steps = @(),
        [AllowNull()][object]$CurrentStep,
        [AllowNull()][object]$Sensor,
        [AllowEmptyCollection()][object[]]$TweakLog = @(),
        [string]$Notes = ''
    )

    $me = Get-Process -Id $PID
    $record = [pscustomobject][ordered]@{
        processId    = $PID
        processStart = $me.StartTime.ToUniversalTime().ToString('o')
        startedAt    = $Started.ToUniversalTime().ToString('o')
        updatedAt    = (Get-Date).ToUniversalTime().ToString('o')
        recipe       = [pscustomobject][ordered]@{ id = $Plan.Id; name = $Plan.Name; overridden = $Plan.Overridden }
        class        = [pscustomobject][ordered]@{ id = $Class.Id; name = $Class.Name }
        hardware     = $Class.Hardware
        expected     = @($Plan.Steps).Count
        currentStep  = $(if ($CurrentStep) { [pscustomobject]@{ id = $CurrentStep.id; name = (Get-BenchKitValue $CurrentStep 'name' $CurrentStep.id) } } else { $null })
        steps        = @($Steps)
        peakCpuTempC = $(if ($Sensor) { $Sensor.PeakCpuTempC } else { $null })
        peakGpuTempC = $(if ($Sensor) { $Sensor.PeakGpuTempC } else { $null })
        tweaks       = @($TweakLog)
        notes        = $Notes
    }
    Save-BenchKitResult -Result $record -Path $Path | Out-Null
}

function ConvertTo-BenchKitUtc {
    # ISO strings stay strings on Windows PowerShell 5.1 but come back from ConvertFrom-Json
    # as DateTime on pwsh 7; take either.
    [CmdletBinding()]
    [OutputType([datetime])]
    param([Parameter(Mandatory)][object]$Value)

    if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
    [datetime]::Parse([string]$Value, [cultureinfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
}

function Test-BenchKitRunAlive {
    # True when the process that wrote the progress file is still that same process.
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][object]$Progress)

    $p = Get-Process -Id ([int]$Progress.processId) -ErrorAction SilentlyContinue
    if (-not $p) { return $false }
    try { return [math]::Abs(($p.StartTime.ToUniversalTime() - (ConvertTo-BenchKitUtc $Progress.processStart)).TotalSeconds) -lt 2 }
    catch { return $true }
}

function Get-BenchKitUnexpectedShutdown {
    # The first Kernel-Power 41 event ("rebooted without cleanly shutting down") since a time, or $null.
    [CmdletBinding()]
    [OutputType([object])]
    param([Parameter(Mandatory)][datetime]$Since)

    try {
        Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = $Since } -ErrorAction Stop |
            Sort-Object TimeCreated | Select-Object -First 1
    }
    catch { $null }
}

function Resolve-BenchKitInterruptedRun {
    <#
    .SYNOPSIS
    Turns every leftover progress file into a result (Fail after a crash, Aborted when
    BenchKit was killed), then undoes run tweaks left in the undo store. Skips anything
    a live BenchKit run still owns. Returns one line per thing it did.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $dir = Get-BenchKitResultsPath
    $live = $false
    $files = @(if (Test-Path -LiteralPath $dir) { Get-ChildItem -LiteralPath $dir -Directory | ForEach-Object { Join-Path $_.FullName 'progress.json' } | Where-Object { Test-Path -LiteralPath $_ } })
    foreach ($file in $files) {
        try {
            $p = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
            if (Test-BenchKitRunAlive -Progress $p) { $live = $true; continue }
            $result = ConvertFrom-BenchKitRunProgress -Progress $p
            $stamp = Split-Path -Path (Split-Path -Path $file -Parent) -Leaf
            $json = Save-BenchKitResult -Result $result -Path (Join-Path -Path $dir -ChildPath "$stamp.json")
            [IO.File]::WriteAllText([IO.Path]::ChangeExtension($json, '.html'), (ConvertTo-BenchKitHtml -Result $result), (New-Object -TypeName Text.UTF8Encoding -ArgumentList $false))
            Remove-Item -LiteralPath $file -Force
            "Run from $($result.startedAt) never finished: saved as $stamp.json, status $($result.status). $($result.reasons[0])"
        }
        catch { Write-Warning "Could not recover ${file}: $($_.Exception.Message)" }
    }
    if ($live) { return }
    $runIds = @(Get-BenchKitTweakCatalog | Where-Object { $_.scope -eq 'run' } | ForEach-Object { $_.id })
    if (-not @(Read-BenchKitTweakStore | Where-Object { $runIds -contains $_.id }).Count) { return }
    foreach ($u in @(Undo-BenchKitTweak -Scope Run -Confirm:$false)) {
        "Run tweak left behind by an unfinished run: $($u.Id) $($u.Status). $($u.Message)"
    }
}

function ConvertFrom-BenchKitRunProgress {
    # Builds a schema-valid result from a progress record.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][object]$Progress)

    $started = ConvertTo-BenchKitUtc $Progress.startedAt
    $updated = ConvertTo-BenchKitUtc $Progress.updatedAt
    $step = Get-BenchKitValue $Progress 'currentStep' $null
    $where = if ($step) { "during step '$($step.id)' ($($step.name))" } else { 'before its first step' }
    $crash = Get-BenchKitUnexpectedShutdown -Since $started.ToLocalTime()
    # WHEA logs a fatal error at the next boot, so after a crash look 10 minutes past it.
    # Without a crash, stop at the last progress write (plus the longest step timeout we ship).
    $until = if ($crash) { $crash.TimeCreated.ToUniversalTime().AddMinutes(10) } else { $updated.AddHours(7) }
    $all = Get-BenchKitWheaEvent -Since $started.ToLocalTime()
    $whea = [pscustomobject]@{ Readable = $all.Readable; Events = @($all.Events | Where-Object { (ConvertTo-BenchKitUtc $_.time) -le $until }) }

    $reasons = New-Object -TypeName System.Collections.Generic.List[string]
    if ($crash) {
        $status = 'Fail'
        $reasons.Add("Windows shut down unexpectedly $where (Kernel-Power 41 at $($crash.TimeCreated.ToString('yyyy-MM-dd HH:mm'))): a crash, freeze or power loss. On an overclocked or undervolted PC this usually means it is not stable.")
    }
    else {
        $status = 'Aborted'
        $reasons.Add("BenchKit stopped $where and never finished, without a Windows crash: its window or console was closed, or the process was killed.")
    }
    if (@($whea.Events).Count) {
        $status = 'Fail'
        $reasons.Add("$(@($whea.Events).Count) WHEA hardware error event(s) logged during the run.")
    }
    $endedAt = if ($crash) { $crash.TimeCreated.ToUniversalTime().ToString('o') } else { $updated.ToUniversalTime().ToString('o') }

    [pscustomobject][ordered]@{
        schemaVersion   = 1
        benchkitVersion = (Get-BenchKitInfo).Version
        startedAt       = $started.ToString('o')
        endedAt         = $endedAt
        status          = $status
        reasons         = @($reasons)
        recipe          = $Progress.recipe
        class           = $Progress.class
        hardware        = $Progress.hardware
        steps           = @(Get-BenchKitValue $Progress 'steps' @())
        sensors         = [pscustomobject][ordered]@{
            source = 'none'; samples = 0
            peakCpuTempC = (Get-BenchKitValue $Progress 'peakCpuTempC' $null); peakGpuTempC = (Get-BenchKitValue $Progress 'peakGpuTempC' $null)
            minPerfLimitPct = $null; warnings = @('The run did not finish; peaks are from the last completed step.')
        }
        whea            = [pscustomobject][ordered]@{ readable = [bool]$whea.Readable; count = @($whea.Events).Count; events = @($whea.Events) }
        tweaks          = @(Get-BenchKitValue $Progress 'tweaks' @())
        notes           = [string](Get-BenchKitValue $Progress 'notes' '')
        interrupted     = [pscustomobject][ordered]@{ step = $(if ($step) { $step.id } else { $null }); unexpectedShutdown = [bool]$crash; recoveredAt = (Get-Date).ToUniversalTime().ToString('o') }
    }
}
