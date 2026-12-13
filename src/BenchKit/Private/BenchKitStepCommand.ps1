# Builds the command line for a recipe step and parses what the tool printed.
# Flags checked 2026-12-12 against https://www.maxon.net/tech-info-cinebench and
# y-cruncher's "Command Lines.txt"; FurMark 2 flags 2026-12-13 against
# https://geeks3d.com/furmark/command-line/; Blender launcher flags against its --help. The Cinebench 2026 console score format is NOT
# documented; the parser accepts the "CB <score>" line earlier Cinebench builds print.

function Get-BenchKitValue {
    <#
    .SYNOPSIS
    Returns $Object.$Name, or $Default when the property is missing or null (StrictMode safe).
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][object]$Object,
        [Parameter(Mandatory)][string]$Name,
        [AllowNull()][object]$Default = $null
    )

    if ($null -ne $Object -and $Object.PSObject.Properties[$Name] -and $null -ne $Object.$Name) { return $Object.$Name }
    $Default
}

function ConvertTo-BenchKitArgument {
    # Quotes one argument for a Windows command line when it holds spaces.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Value)

    if ($Value -match '[\s"]') { '"' + ($Value -replace '"', '\"') + '"' } else { $Value }
}

function Get-BenchKitStepCommand {
    <#
    .SYNOPSIS
    Returns FilePath, Arguments (one string), WorkingDirectory, OutFile, ErrFile,
    OutputDir and OwnConsole for one tool step. Paths here never go into the result JSON.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][object]$Step,
        [Parameter(Mandatory)][string]$ExePath,
        [Parameter(Mandatory)][string]$LogDir
    )

    $id = $Step.id
    $exe = ConvertTo-BenchKitArgument -Value $ExePath
    $outputDir = $null
    $ownConsole = $false
    switch ($Step.kind) {
        'cinebench' {
            $test = Get-BenchKitValue -Object $Step -Name 'test' -Default 'multi'
            $flag = switch ($test) {
                'single' { 'g_CinebenchCpu1Test=true' }
                'multi' { 'g_CinebenchCpuXTest=true' }
                default { throw "Unknown Cinebench test '$test' in step '$id'. Use single or multi." }
            }
            $min = [int](Get-BenchKitValue -Object $Step -Name 'minDurationSec' -Default 0)
            $tail = if ($min -gt 0) { " g_CinebenchMinimumTestDuration=$min" } else { '' }
            # Cinebench prints its result only to the console it attaches to (Maxon's
            # start "parentconsole" /b /wait recipe), never to stdout or a file. So it runs
            # under Helpers\Invoke-CinebenchConsole.ps1 in a hidden console of its own, which
            # saves that console's text to OutFile. Windows PowerShell, for its console host.
            $helper = Join-Path -Path (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Helpers') -ChildPath 'Invoke-CinebenchConsole.ps1'
            $file = '{0}\System32\WindowsPowerShell\v1.0\powershell.exe' -f $(if ($env:SystemRoot) { $env:SystemRoot } else { 'C:\Windows' })
            $outFile = Join-Path -Path $LogDir -ChildPath "$id.out.txt"
            $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File {0} -Exe {1} -TestArguments "{2}" -OutFile {3}' -f (ConvertTo-BenchKitArgument -Value $helper), $exe, "$flag$tail", (ConvertTo-BenchKitArgument -Value $outFile)
            $ownConsole = $true
        }
        'ycruncher-bench' {
            $size = [string](Get-BenchKitValue -Object $Step -Name 'size' -Default '1b')
            if ($size -notmatch '^[0-9.]+[mbtMG]$') { throw "Bad y-cruncher size '$size' in step '$id'." }
            $outputDir = Join-Path -Path $LogDir -ChildPath "$id-output"
            $file = $ExePath
            $arguments = "skip-warnings pause:-2 bench $size -od:0 -o $(ConvertTo-BenchKitArgument -Value $outputDir)"
        }
        'ycruncher-stress' {
            $total = [int](Get-BenchKitValue -Object $Step -Name 'durationSec' -Default 300)
            $per = [int](Get-BenchKitValue -Object $Step -Name 'perTestSec' -Default 60)
            $mem = Get-BenchKitValue -Object $Step -Name 'memory' -Default $null
            if ($mem -and "$mem" -notmatch '^[0-9.]+[KMGT]?$') { throw "Bad y-cruncher memory '$mem' in step '$id'." }
            $memArg = if ($mem) { " -M:$mem" } else { '' }
            $file = $ExePath
            $arguments = "skip-warnings pause:-2 stress$memArg -D:$per -TL:$total"
        }
        { $_ -in 'furmark-bench', 'furmark-stress' } {
            $api = [string](Get-BenchKitValue -Object $Step -Name 'api' -Default 'gl')
            if ($api -notin 'gl', 'vk') { throw "Unknown FurMark api '$api' in step '$id'. Use gl or vk." }
            # --log-gpu-data wrote no CSV anywhere on a real run (2.10.2, RTX 5080), so it is
            # left out; LHM records the GPU. FurMark also appends to _scores.csv next to its exe.
            $common = "--demo furmark-$api --benchmark --no-score-box"
            if ($Step.kind -eq 'furmark-bench') {
                $preset = [string](Get-BenchKitValue -Object $Step -Name 'preset' -Default '1080')
                if ($preset -notin '1080', '1440', '2160') { throw "Unknown FurMark preset '$preset' in step '$id'. Use 1080, 1440 or 2160." }
                $arguments = "$common --p$preset"
            }
            else {
                # Custom settings: --duration-ms sets the length (presets ignore it); --max-time
                # is the same limit in seconds, as a backstop.
                $w = [int](Get-BenchKitValue -Object $Step -Name 'width' -Default 1920)
                $h = [int](Get-BenchKitValue -Object $Step -Name 'height' -Default 1080)
                $sec = [int](Get-BenchKitValue -Object $Step -Name 'durationSec' -Default 600)
                if ($w -lt 320 -or $h -lt 240 -or $sec -lt 10) { throw "FurMark stress step '$id' needs width >= 320, height >= 240 and durationSec >= 10." }
                $arguments = "$common --width $w --height $h --duration-ms $($sec * 1000) --max-time $sec"
            }
            $file = $ExePath
        }
        'blender' {
            # Helpers\Invoke-BlenderBenchmark.ps1 fetches the Blender build and scenes the
            # launcher needs (cached after the first run), then benchmarks and saves the JSON.
            $version = [string](Get-BenchKitValue -Object $Step -Name 'blenderVersion' -Default '4.5.0')
            if ($version -notmatch '^\d+\.\d+\.\d+$') { throw "Bad Blender version '$version' in step '$id'." }
            $device = [string](Get-BenchKitValue -Object $Step -Name 'device' -Default 'auto')
            if ($device -notin 'auto', 'OPTIX', 'CUDA', 'HIP', 'ONEAPI', 'CPU') { throw "Unknown Blender device '$device' in step '$id'. Use auto, OPTIX, CUDA, HIP, ONEAPI or CPU." }
            $scenes = @(Get-BenchKitValue -Object $Step -Name 'scenes' -Default @('monster', 'junkshop', 'classroom'))
            foreach ($sc in $scenes) { if ("$sc" -notmatch '^[a-z0-9_-]+$') { throw "Bad Blender scene '$sc' in step '$id'." } }
            $helper = Join-Path -Path (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Helpers') -ChildPath 'Invoke-BlenderBenchmark.ps1'
            $file = '{0}\System32\WindowsPowerShell\v1.0\powershell.exe' -f $(if ($env:SystemRoot) { $env:SystemRoot } else { 'C:\Windows' })
            $jsonFile = Join-Path -Path $LogDir -ChildPath "$id.json"
            # BenchKit's own launcher cache (tools/ is gitignored), not %LOCALAPPDATA%: on a real
            # run (2026-12-13) a Blender in the default cache would not start (side-by-side error)
            # while the same files in a fresh folder did.
            $cache = Join-Path -Path (Join-Path -Path (Get-BenchKitRoot) -ChildPath 'tools') -ChildPath 'blender-cache'
            $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File {0} -Exe {1} -Version {2} -Device {3} -Scenes {4} -JsonFile {5} -CacheDir {6}' -f (ConvertTo-BenchKitArgument -Value $helper), $exe, $version, $device, ($scenes -join ','), (ConvertTo-BenchKitArgument -Value $jsonFile), (ConvertTo-BenchKitArgument -Value $cache)
            $outputDir = $LogDir
        }
        default { throw "Step '$id' has kind '$($Step.kind)', which has no command." }
    }
    $outFile = Join-Path -Path $LogDir -ChildPath "$id.out.txt"
    $exitFile = $null
    $visible = $false
    if ($Step.kind -like 'ycruncher-*' -or $Step.kind -eq 'blender') {
        # In a window of its own that the person can watch: conhost runs
        # Helpers\Invoke-ConsoleCapture.ps1, which runs the command and saves its console text.
        # Blender's CLI has no window of its own, so its download and render progress shows
        # here (John never saw it run hidden, 2026-12-13).
        $helper = Join-Path -Path (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Helpers') -ChildPath 'Invoke-ConsoleCapture.ps1'
        $root = if ($env:SystemRoot) { $env:SystemRoot } else { 'C:\Windows' }
        $exitFile = Join-Path -Path $LogDir -ChildPath "$id.exit.txt"
        $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($arguments))
        $arguments = '{0} -NoProfile -NonInteractive -ExecutionPolicy Bypass -File {1} -Exe {2} -ArgumentsBase64 {3} -OutFile {4} -ExitFile {5} -Title "BenchKit: {6}"' -f
            ('{0}\System32\WindowsPowerShell\v1.0\powershell.exe' -f $root), (ConvertTo-BenchKitArgument -Value $helper), (ConvertTo-BenchKitArgument -Value $file), $encoded,
            (ConvertTo-BenchKitArgument -Value $outFile), (ConvertTo-BenchKitArgument -Value $exitFile), ((Get-BenchKitValue -Object $Step -Name 'name' -Default $id) -replace '"', "'")
        $file = '{0}\System32\conhost.exe' -f $root
        $visible = $true
    }
    [pscustomobject]@{
        FilePath         = $file
        Arguments        = $arguments
        WorkingDirectory = Split-Path -Path $ExePath -Parent
        OutFile          = $outFile
        ErrFile          = Join-Path -Path $LogDir -ChildPath "$id.err.txt"
        OutputDir        = $outputDir
        # Start in a hidden console of its own, without redirection (the helper writes OutFile).
        OwnConsole       = $ownConsole
        # Start in a visible window of its own; the helper writes OutFile and the exit code to ExitFile.
        VisibleConsole   = $visible
        ExitFile         = $exitFile
    }
}

function ConvertFrom-BenchKitNumber {
    # "1,234.56" -> 1234.56 (thousands commas dropped; invariant culture).
    [CmdletBinding()]
    [OutputType([double])]
    param([Parameter(Mandatory)][string]$Text)

    [double]::Parse(($Text -replace ',', ''), [Globalization.CultureInfo]::InvariantCulture)
}

function ConvertFrom-BenchKitStepOutput {
    <#
    .SYNOPSIS
    Parses a step's console text (and y-cruncher's validation file) into Score
    (value, unit, higherIsBetter, or $null) and Error (a message, or $null).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][object]$Step,
        [AllowEmptyString()][string]$Text = '',
        [string]$OutputDir
    )

    # Drop ANSI colour codes and carriage-return progress redraws.
    $clean = ($Text -replace ([string][char]27 + '\[[0-9;?]*[A-Za-z]'), '') -replace "`r(?!`n)", "`n"
    $score = $null
    $err = $null
    $num = '([0-9][0-9,]*(?:\.[0-9]+)?)'

    switch ($Step.kind) {
        'cinebench' {
            $m = [regex]::Matches($clean, "(?im)^\s*CB\s+$num")
            if ($m.Count) { $score = [pscustomobject]@{ value = (ConvertFrom-BenchKitNumber -Text $m[$m.Count - 1].Groups[1].Value); unit = 'pts'; higherIsBetter = $true } }
        }
        'ycruncher-bench' {
            $sources = @()
            if ($OutputDir -and (Test-Path -LiteralPath $OutputDir)) {
                $sources += @(Get-ChildItem -LiteralPath $OutputDir -Filter '*.txt' -File -Recurse | Sort-Object LastWriteTime -Descending |
                        ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw })
            }
            $sources += $clean
            foreach ($s in $sources) {
                $m = [regex]::Match([string]$s, "(?i)Total Computation Time:\s*$num\s*seconds")
                if ($m.Success) { $score = [pscustomobject]@{ value = (ConvertFrom-BenchKitNumber -Text $m.Groups[1].Value); unit = 's'; higherIsBetter = $false }; break }
            }
            $err = Find-BenchKitOutputError -Text $clean
        }
        'ycruncher-stress' { $err = Find-BenchKitOutputError -Text $clean }
        { $_ -in 'furmark-bench', 'furmark-stress' } {
            # FurMark 2.10.2 prints a "[ Demo Quick Stats ]" block to stdout at the end, seen
            # for real on 2026-12-13: "- SCORE                : 22935". A stress run prints
            # one too, so it gets a score as well (only the benchmark needs one to pass).
            $m = [regex]::Matches($clean, "(?im)^\s*-?\s*SCORE\s*:\s*$num")
            if ($m.Count) { $score = [pscustomobject]@{ value = (ConvertFrom-BenchKitNumber -Text $m[$m.Count - 1].Groups[1].Value); unit = 'pts'; higherIsBetter = $true } }
        }
        'blender' {
            # Blender's own score: samples per minute, summed over the scenes. The helper
            # saves the launcher's --json output to <step id>.json beside the step log.
            $json = ''
            $file = if ($OutputDir) { Join-Path -Path $OutputDir -ChildPath "$($Step.id).json" } else { $null }
            if ($file -and (Test-Path -LiteralPath $file)) { $json = [string](Get-Content -LiteralPath $file -Raw) }
            $spm = Get-BenchKitBlenderSampleRate -Text $(if ($json) { $json } else { $clean })
            $expected = @(Get-BenchKitValue -Object $Step -Name 'scenes' -Default @()).Count
            if ($spm.Count -and ($expected -eq 0 -or $spm.Count -ge $expected)) {
                $score = [pscustomobject]@{ value = [math]::Round(($spm | Measure-Object -Sum).Sum, 2); unit = 'samples/min'; higherIsBetter = $true }
            }
            elseif ($spm.Count) { $err = "Blender Benchmark scored $($spm.Count) of $expected scenes." }
            if (-not $score -and $clean -match '(?i)side-by-side configuration is incorrect') {
                $err = 'Blender would not start (Windows side-by-side error). Delete tools\blender-cache in the BenchKit folder and run again to re-download it.'
            }
        }
        default { }
    }
    [pscustomobject]@{ Score = $score; Error = $err }
}

function Find-BenchKitOutputError {
    # First line that looks like a computation error. Not verified against a real
    # failing y-cruncher run; exit code and WHEA are the primary failure signals.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Text = '')

    $pattern = '(?i)(\bfailed\b|\bmismatch\b|errors? detected|\bexception\b|^\s*error\b)'
    foreach ($line in ($Text -split "`n")) {
        if ($line -match $pattern -and $line -notmatch '(?i)\b0 errors?\b|no errors') { return $line.Trim() }
    }
    $null
}

function Get-BenchKitBlenderSampleRate {
    <#
    .SYNOPSIS
    Every samples_per_minute value in the launcher's JSON (one per scene). Reads it as JSON
    first and falls back to a text match, so log lines around the JSON do not matter.
    #>
    [CmdletBinding()]
    [OutputType([object[]], [array])]
    param([AllowEmptyString()][string]$Text = '')

    $values = New-Object -TypeName System.Collections.Generic.List[double]
    $walk = {
        param($node)
        if ($null -eq $node) { return }
        if ($node -is [Collections.IEnumerable] -and $node -isnot [string]) { foreach ($n in $node) { & $walk $n }; return }
        if ($node -is [pscustomobject]) {
            foreach ($p in $node.PSObject.Properties) {
                if ($p.Name -eq 'samples_per_minute' -and $null -ne $p.Value) { $values.Add([double]$p.Value) }
                else { & $walk $p.Value }
            }
        }
    }
    $start = $Text.IndexOf('[')
    $end = $Text.LastIndexOf(']')
    if ($start -ge 0 -and $end -gt $start) {
        try { & $walk ($Text.Substring($start, $end - $start + 1) | ConvertFrom-Json -ErrorAction Stop) }
        catch { Write-Verbose "Blender output is not plain JSON: $($_.Exception.Message)" }
    }
    if (-not $values.Count) {
        foreach ($m in [regex]::Matches($Text, '"samples_per_minute"\s*:\s*([0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)')) {
            $values.Add([double]::Parse($m.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture))
        }
    }
    , $values.ToArray()
}
