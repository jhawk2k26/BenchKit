function Invoke-BenchKitRun {
    <#
    .SYNOPSIS
    Runs a recipe: applies the class's run-scoped tweaks, runs each step while sampling
    sensors, checks WHEA events, undoes the tweaks, then writes results/<timestamp>.json
    and a matching .html report.

    .DESCRIPTION
    -WhatIf lists the steps and tweaks and changes nothing. Missing tools skip their
    step (the run is then Incomplete, never Pass). Ctrl+C stops the current tool,
    undoes the tweaks and still writes the result, marked Aborted. If the PC crashes or
    BenchKit is killed, the next run (or the window opening) saves what was done as a
    Fail (Windows crashed) or Aborted result and undoes the run tweaks left behind.
    Run elevated for CPU temperatures and for the tweaks' restore point; without
    elevation the run still happens, without those.

    -CloseBackground closes background apps first (every High and Medium impact app from
    Get-BenchKitBackgroundApp), -BackgroundId closes exactly the ones named. The result
    gets a background block: the names closed and the session load before and after.
    Afterwards -AfterRun Ask (the default, in a console) asks: restart them, keep them off
    (until you restart them or Windows restarts; nothing is disabled) or run again.

    Sharing: a run first retries the outbox (results you pressed Share on that could not
    be sent). After a finished run, -Share Ask (the default, in a console, once a submit
    URL is set) shows the exact share JSON and asks once: Share, Not now or Never ask.
    Nothing is sent without that yes. -Share Never skips the question.

    .EXAMPLE
    Invoke-BenchKitRun -WhatIf

    .EXAMPLE
    Invoke-BenchKitRun -Recipe standard -Notes 'Stock settings, fresh paste' -OpenReport

    .EXAMPLE
    Invoke-BenchKitRun -CloseBackground -AfterRun Restart
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType([pscustomobject])]
    param(
        [ValidateNotNullOrEmpty()]
        [string]$Recipe = 'quick',

        [object]$Class,

        [string]$Notes = '',

        # Skip the run-scoped tweaks (sleep and display timeouts).
        [switch]$NoTweaks,

        [switch]$OpenReport,

        # Close the High and Medium impact background apps before the run.
        [switch]$CloseBackground,

        # Close exactly these background apps (ids from Get-BenchKitBackgroundApp) before the run.
        [string[]]$BackgroundId,

        # What to do with closed apps afterwards. Ask works in a console; elsewhere it acts as
        # KeepOff. Later does nothing and says nothing (the GUI asks by itself).
        [ValidateSet('Ask', 'Restart', 'KeepOff', 'Later')]
        [string]$AfterRun = 'Ask',

        # Ask (console only) whether to share the result afterwards, or Never.
        [ValidateSet('Ask', 'Never')]
        [string]$Share = 'Ask'
    )

    if (-not $Class) { $Class = Get-BenchKitClass }
    $plan = Get-BenchKitRecipe -Id $Recipe -Class $Class
    $toolIds = @($plan.Steps | ForEach-Object { Get-BenchKitValue $_ 'tool' $null } | Where-Object { $_ } | Select-Object -Unique)
    $tools = @{}
    if ($toolIds) { foreach ($t in @(Get-BenchKitTool -Id $toolIds)) { $tools[$t.Id] = $t } }

    $missing = @($toolIds | Where-Object { -not $tools.ContainsKey($_) -or -not $tools[$_].Installed })
    $list = ($plan.Steps | ForEach-Object { $_.name }) -join '; '
    $tweakNote = if ($NoTweaks) { 'no tweaks' } else { 'run-scoped tweaks applied then undone' }
    if (-not $PSCmdlet.ShouldProcess('this PC', "Run recipe '$($plan.Name)' ($tweakNote): $list")) {
        foreach ($s in $plan.Steps) {
            $tid = Get-BenchKitValue $s 'tool' $null
            $msg = if ($tid -and $missing -contains $tid) { "Would be skipped: $tid is not installed." } else { $s.kind }
            [pscustomobject]@{ Id = $s.id; Name = $s.name; Status = 'WhatIf'; Message = $msg }
        }
        if (-not $NoTweaks) { Get-BenchKitTweak -Class $Class -Scope Run | ForEach-Object { [pscustomobject]@{ Id = $_.Id; Name = $_.Name; Status = 'WhatIf'; Message = "Tweak for the run: $($_.Current) -> $($_.Target)" } } }
        if ($CloseBackground -or $BackgroundId) {
            $ids = if ($BackgroundId) { $BackgroundId } else { @(Get-BenchKitBackgroundApp | Where-Object { $_.Suggested } | ForEach-Object { $_.Id }) }
            if ($ids) { Stop-BenchKitBackgroundApp -Id $ids -WhatIf }
        }
        return
    }
    # A run that died (crash, power loss, closed console) left a progress file and maybe run tweaks.
    foreach ($line in @(Resolve-BenchKitInterruptedRun)) { Write-Warning $line }
    # Results the user already chose to share that could not be sent last time.
    try {
        foreach ($o in @(Send-BenchKitOutbox -Confirm:$false -WarningAction SilentlyContinue)) {
            if ($o.Status -eq 'Queued') { Write-Verbose "Outbox: $($o.Name) $($o.Message)" } else { Write-Warning "Outbox: $($o.Name) $($o.Status). $($o.Message)" }
        }
    }
    catch { Write-Warning "Outbox not retried: $($_.Exception.Message)" }
    foreach ($m in $missing) { Write-Warning "$m is not installed; its steps will be skipped. Install-BenchKitTool -Id $m" }
    $background = $null
    if ($CloseBackground -or $BackgroundId) { $background = Close-BenchKitRunBackground -Id $BackgroundId }
    elseif (@(Read-BenchKitBackgroundStore)) { $background = Get-BenchKitBackgroundBlock }

    $started = Get-Date
    $stamp = $started.ToString('yyyyMMdd-HHmmss')
    $resultsDir = Get-BenchKitResultsPath
    $logDir = Join-Path -Path $resultsDir -ChildPath $stamp
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    $progressFile = Join-Path -Path $logDir -ChildPath 'progress.json'
    $progress = @{ Path = $progressFile; Started = $started; Plan = $plan; Class = $Class; Notes = $Notes }
    Write-BenchKitRunProgress @progress

    $tweakLog = New-Object -TypeName System.Collections.Generic.List[object]
    $applied = @()
    $sensor = $null
    $steps = New-Object -TypeName System.Collections.Generic.List[object]
    $aborted = $true
    $result = $null
    try {
        if (-not $NoTweaks) {
            try {
                foreach ($t in @(Invoke-BenchKitTweak -Class $Class -Scope Run -Confirm:$false)) {
                    $tweakLog.Add([pscustomobject]@{ id = $t.Id; status = $t.Status; message = $t.Message })
                    if ($t.Status -eq 'Applied') { $applied += $t.Id }
                }
            }
            catch {
                Write-Warning "Run tweaks not applied: $($_.Exception.Message)"
                $tweakLog.Add([pscustomobject]@{ id = 'run-tweaks'; status = 'Failed'; message = $_.Exception.Message })
            }
        }
        $sensor = Open-BenchKitSensor
        foreach ($w in $sensor.Warnings) { Write-Warning $w }
        foreach ($s in $plan.Steps) {
            Write-BenchKitRunProgress @progress -Steps $steps.ToArray() -CurrentStep $s -Sensor $sensor -TweakLog $tweakLog.ToArray()
            $steps.Add((Invoke-BenchKitStep -Step $s -Tools $tools -LogDir $logDir -Sensor $sensor))
        }
        $aborted = $false
    }
    finally {
        if ($applied) {
            try {
                foreach ($u in @(Undo-BenchKitTweak -Id $applied -Confirm:$false)) {
                    $tweakLog.Add([pscustomobject]@{ id = $u.Id; status = $u.Status; message = $u.Message })
                }
            }
            catch { Write-Warning "Undo of run tweaks failed: $($_.Exception.Message). Run Undo-BenchKitTweak -Scope Run." }
        }
        Close-BenchKitSensor -Session $sensor
        $whea = Get-BenchKitWheaEvent -Since $started
        $sensorData = [pscustomobject][ordered]@{
            source          = $(if ($sensor) { $sensor.Source } else { 'none' })
            samples         = $(if ($sensor) { $sensor.Samples } else { 0 })
            peakCpuTempC    = $(if ($sensor) { $sensor.PeakCpuTempC } else { $null })
            peakGpuTempC    = $(if ($sensor) { $sensor.PeakGpuTempC } else { $null })
            gpu             = $(if ($sensor) { ConvertTo-BenchKitGpuSensorData -Peak (Get-BenchKitValue $sensor 'Gpu' $null) } else { $null })
            minPerfLimitPct = $(if ($sensor) { $sensor.MinPerfLimitPct } else { $null })
            warnings        = @(if ($sensor) { $sensor.Warnings })
        }
        $verdict = Get-BenchKitRunStatus -Steps $steps.ToArray() -Whea $whea -Sensors $sensorData -Pass $plan.Pass -ExpectedSteps @($plan.Steps).Count -Aborted:$aborted
        $result = [pscustomobject][ordered]@{
            schemaVersion   = 1
            benchkitVersion = (Get-BenchKitInfo).Version
            startedAt       = $started.ToUniversalTime().ToString('o')
            endedAt         = (Get-Date).ToUniversalTime().ToString('o')
            status          = $verdict.Status
            reasons         = @($verdict.Reasons)
            recipe          = [pscustomobject][ordered]@{ id = $plan.Id; name = $plan.Name; overridden = $plan.Overridden }
            class           = [pscustomobject][ordered]@{ id = $Class.Id; name = $Class.Name }
            hardware        = $Class.Hardware
            steps           = $steps.ToArray()
            sensors         = $sensorData
            whea            = [pscustomobject][ordered]@{ readable = [bool]$whea.Readable; count = @($whea.Events).Count; events = @($whea.Events) }
            tweaks          = $tweakLog.ToArray()
            background      = $background
            notes           = $Notes
        }
        $jsonPath = Save-BenchKitResult -Result $result -Path (Join-Path -Path $resultsDir -ChildPath "$stamp.json")
        $htmlPath = [IO.Path]::ChangeExtension($jsonPath, '.html')
        [IO.File]::WriteAllText($htmlPath, (ConvertTo-BenchKitHtml -Result $result -Comparison (Get-BenchKitReportBaseline -Result $result)), (New-Object -TypeName Text.UTF8Encoding -ArgumentList $false))
        Remove-Item -LiteralPath $progressFile -Force -ErrorAction SilentlyContinue
        Write-Verbose "Result: $jsonPath"
    }

    $result | Add-Member -NotePropertyName ResultPath -NotePropertyValue $jsonPath -PassThru |
        Add-Member -NotePropertyName ReportPath -NotePropertyValue $htmlPath -PassThru
    if ($OpenReport) { Invoke-Item -LiteralPath $htmlPath }

    # Apps BenchKit closed (in this run or an earlier one) and has not restored.
    $pending = @(Read-BenchKitBackgroundStore | ForEach-Object { [string]$_.name })
    if (-not $pending -or $AfterRun -eq 'Later') {
        Request-BenchKitRunShare -Result $result -Share $Share
        return
    }
    $choice = $AfterRun
    if ($choice -eq 'Ask') { $choice = if (Test-BenchKitInteractive) { Read-BenchKitBackgroundChoice -Name $pending } else { 'KeepOff' } }
    switch ($choice) {
        'Restart' {
            foreach ($r in @(Start-BenchKitBackgroundApp -Confirm:$false)) {
                Write-Verbose ('{0}: {1}. {2}' -f $r.Name, $r.Status, $r.Message)
                if ($r.Status -notin 'Restarted', 'AlreadyRunning') { Write-Warning "$($r.Name): $($r.Message)" }
            }
        }
        'KeepOff' { Write-Warning ('Still closed: {0}. They stay off only until you restart them (Start-BenchKitBackgroundApp) or Windows restarts. Nothing was disabled.' -f ($pending -join ', ')) }
        'Again' {
            Request-BenchKitRunShare -Result $result -Share $Share
            $again = @{ Recipe = $Recipe; Class = $Class; Notes = $Notes; NoTweaks = $NoTweaks; OpenReport = $OpenReport; AfterRun = $AfterRun; Share = $Share; Confirm = $false }
            Invoke-BenchKitRun @again
            return
        }
    }
    Request-BenchKitRunShare -Result $result -Share $Share
}
