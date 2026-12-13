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

    .EXAMPLE
    Invoke-BenchKitRun -WhatIf

    .EXAMPLE
    Invoke-BenchKitRun -Recipe standard -Notes 'Stock settings, fresh paste' -OpenReport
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

        [switch]$OpenReport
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
        return
    }
    # A run that died (crash, power loss, closed console) left a progress file and maybe run tweaks.
    foreach ($line in @(Resolve-BenchKitInterruptedRun)) { Write-Warning $line }
    foreach ($m in $missing) { Write-Warning "$m is not installed; its steps will be skipped. Install-BenchKitTool -Id $m" }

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
            notes           = $Notes
        }
        $jsonPath = Save-BenchKitResult -Result $result -Path (Join-Path -Path $resultsDir -ChildPath "$stamp.json")
        $htmlPath = [IO.Path]::ChangeExtension($jsonPath, '.html')
        [IO.File]::WriteAllText($htmlPath, (ConvertTo-BenchKitHtml -Result $result), (New-Object -TypeName Text.UTF8Encoding -ArgumentList $false))
        Remove-Item -LiteralPath $progressFile -Force -ErrorAction SilentlyContinue
        Write-Verbose "Result: $jsonPath"
    }

    $result | Add-Member -NotePropertyName ResultPath -NotePropertyValue $jsonPath -PassThru |
        Add-Member -NotePropertyName ReportPath -NotePropertyValue $htmlPath -PassThru
    if ($OpenReport) { Invoke-Item -LiteralPath $htmlPath }
}
