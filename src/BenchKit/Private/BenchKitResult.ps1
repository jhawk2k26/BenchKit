# Step execution, pass/fail rules, and the results/ folder.

function Get-BenchKitResultsPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    Join-Path -Path (Get-BenchKitRoot) -ChildPath 'results'
}

function Invoke-BenchKitStep {
    <#
    .SYNOPSIS
    Runs one recipe step and returns its result record (no file paths in it).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][object]$Step,
        [Parameter(Mandatory)][hashtable]$Tools,
        [Parameter(Mandatory)][string]$LogDir,
        [AllowNull()][object]$Sensor
    )

    $toolId = Get-BenchKitValue $Step 'tool' $null
    $settings = [ordered]@{}
    foreach ($p in $Step.PSObject.Properties) { if ($p.Name -notin 'id', 'name', 'kind', 'tool', 'timeoutSec') { $settings[$p.Name] = $p.Value } }
    $r = [ordered]@{
        id = $Step.id; name = (Get-BenchKitValue $Step 'name' $Step.id); kind = $Step.kind; tool = $toolId
        settings = [pscustomobject]$settings; status = 'Skipped'; score = $null; exitCode = $null; durationSec = 0; message = ''
        peakCpuTempC = $null; peakGpuTempC = $null
    }
    Write-Verbose "Step $($Step.id): $($r.name)"
    Enter-BenchKitSensorStep -Session $Sensor
    # Every way out of this step records its own peak temperatures.
    $finish = {
        if ($Sensor -and $Sensor.PSObject.Properties['StepPeakCpuTempC']) {
            $r.peakCpuTempC = $Sensor.StepPeakCpuTempC
            $r.peakGpuTempC = $Sensor.StepPeakGpuTempC
        }
        [pscustomobject]$r
    }
    try {
        if ($Step.kind -eq 'idle') {
            $r.durationSec = Invoke-BenchKitWait -Seconds ([int](Get-BenchKitValue $Step 'durationSec' 30)) -Sensor $Sensor
            $r.status = 'Pass'
            return (& $finish)
        }
        $tool = if ($toolId -and $Tools.ContainsKey($toolId)) { $Tools[$toolId] } else { $null }
        if (-not $tool -or -not $tool.Installed -or -not $tool.Path) {
            $r.message = "$toolId is not installed. Install it with: Install-BenchKitTool -Id $toolId"
            return (& $finish)
        }
        $cmd = Get-BenchKitStepCommand -Step $Step -ExePath $tool.Path -LogDir $LogDir
        if ($cmd.OutputDir) { New-Item -ItemType Directory -Path $cmd.OutputDir -Force | Out-Null }
        $proc = Invoke-BenchKitProcess -Command $cmd -TimeoutSec ([int](Get-BenchKitValue $Step 'timeoutSec' 0)) -Sensor $Sensor
        # A tool that leaves a window or helper running would eat the next step's CPU.
        $left = @(Close-BenchKitToolProcess -ExePath $tool.Path)
        if ($left) { Write-Warning "$($Step.id): closed $($left -join ', ') still running after the step." }
        $r.exitCode = $proc.ExitCode
        $r.durationSec = $proc.DurationSec
        $text = ''
        foreach ($f in $cmd.OutFile, $cmd.ErrFile) {
            if (Test-Path -LiteralPath $f) { $text += [string](Get-Content -LiteralPath $f -Raw) + "`n" }
        }
        $parsed = ConvertFrom-BenchKitStepOutput -Step $Step -Text $text -OutputDir $cmd.OutputDir
        $r.score = $parsed.Score
        $needsScore = $Step.kind -in 'cinebench', 'ycruncher-bench', 'furmark-bench', 'blender'
        if ($proc.TimedOut) { $r.status = 'Fail'; $r.message = "Timed out after $($proc.DurationSec) s and was stopped." }
        elseif ($proc.ExitCode -ne 0) { $r.status = 'Fail'; $r.message = "Exited with code $($proc.ExitCode)." }
        elseif ($parsed.Error) { $r.status = 'Fail'; $r.message = $parsed.Error }
        elseif ($needsScore -and -not $parsed.Score) { $r.status = 'Unknown'; $r.message = 'Finished, but no score was found in its output. See the step log in the results folder.' }
        else { $r.status = 'Pass' }
    }
    catch {
        $r.status = 'Fail'
        $r.message = $_.Exception.Message
        Write-Warning "$($Step.id): $($r.message)"
    }
    & $finish
}

function Get-BenchKitRunStatus {
    <#
    .SYNOPSIS
    Pass, Fail, Incomplete or Aborted, plus the reasons (pure; tested directly).
    Fail beats Incomplete: any failed step, any WHEA event, or a temperature over the
    recipe's limit fails the run.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyCollection()][object[]]$Steps = @(),
        [Parameter(Mandatory)][object]$Whea,
        [AllowNull()][object]$Sensors,
        [AllowNull()][object]$Pass,
        [int]$ExpectedSteps = 0,
        [switch]$Aborted
    )

    $fail = New-Object -TypeName System.Collections.Generic.List[string]
    $incomplete = New-Object -TypeName System.Collections.Generic.List[string]
    foreach ($s in $Steps) {
        switch ($s.status) {
            'Pass' { }
            'Fail' { $fail.Add("$($s.id): $($s.message)") }
            default { $incomplete.Add("$($s.id): $($s.status). $($s.message)") }
        }
    }
    if ((Get-BenchKitValue $Pass 'noWhea' $true)) {
        if (-not $Whea.Readable) { $incomplete.Add('WHEA events could not be read.') }
        elseif (@($Whea.Events).Count) { $fail.Add("$(@($Whea.Events).Count) WHEA hardware error event(s) logged during the run.") }
    }
    foreach ($pair in @(@('maxCpuTempC', 'PeakCpuTempC', 'CPU'), @('maxGpuTempC', 'PeakGpuTempC', 'GPU'))) {
        $limit = Get-BenchKitValue $Pass $pair[0] $null
        $peak = Get-BenchKitValue $Sensors $pair[1] $null
        if ($null -ne $limit -and $null -ne $peak -and [double]$peak -gt [double]$limit) { $fail.Add("$($pair[2]) peaked at $peak C, over the $limit C limit.") }
        elseif ($null -ne $limit -and $null -eq $peak) { $incomplete.Add("$($pair[2]) temperature limit set but no temperature was recorded.") }
    }
    if ($Aborted -or @($Steps).Count -lt $ExpectedSteps) { $incomplete.Insert(0, 'The run was stopped before every step finished.') }

    $status = if ($fail.Count) { 'Fail' } elseif ($Aborted -or @($Steps).Count -lt $ExpectedSteps) { 'Aborted' } elseif ($incomplete.Count) { 'Incomplete' } else { 'Pass' }
    [pscustomobject]@{ Status = $status; Reasons = @($fail) + @($incomplete) }
}

function Save-BenchKitResult {
    <#
    .SYNOPSIS
    Writes results/<stamp>.json (UTF-8, no BOM) and returns its path.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][object]$Result,
        [Parameter(Mandatory)][string]$Path
    )

    $dir = Split-Path -Path $Path -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $json = $Result | ConvertTo-Json -Depth 12
    $tmp = "$Path.tmp"
    [IO.File]::WriteAllText($tmp, $json, (New-Object -TypeName Text.UTF8Encoding -ArgumentList $false))
    Move-Item -LiteralPath $tmp -Destination $Path -Force
    $Path
}

function Resolve-BenchKitResult {
    # Accepts a result object or a path to a result JSON; returns the object.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][object]$InputObject)

    if ($InputObject -is [string] -or $InputObject -is [IO.FileInfo]) {
        $raw = if ($InputObject -is [IO.FileInfo]) { $InputObject.FullName } else { $InputObject }
        $path = (Resolve-Path -LiteralPath $raw -ErrorAction Stop).ProviderPath
        $obj = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        $obj | Add-Member -NotePropertyName ResultPath -NotePropertyValue $path -Force
        return $obj
    }
    $InputObject
}
