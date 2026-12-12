# Builds the command line for a recipe step and parses what the tool printed.
# Flags checked 2026-12-12 against https://www.maxon.net/tech-info-cinebench and
# y-cruncher's "Command Lines.txt". The Cinebench 2026 console score format is NOT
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
        default { throw "Step '$id' has kind '$($Step.kind)', which has no command." }
    }
    [pscustomobject]@{
        FilePath         = $file
        Arguments        = $arguments
        WorkingDirectory = Split-Path -Path $ExePath -Parent
        OutFile          = Join-Path -Path $LogDir -ChildPath "$id.out.txt"
        ErrFile          = Join-Path -Path $LogDir -ChildPath "$id.err.txt"
        OutputDir        = $outputDir
        # Start in a hidden console of its own, without redirection (the helper writes OutFile).
        OwnConsole       = $ownConsole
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
