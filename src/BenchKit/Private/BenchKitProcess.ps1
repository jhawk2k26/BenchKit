# Runs one tool process with a timeout, sampling sensors while it runs, and reads
# WHEA-Logger events. Kept apart from Invoke-BenchKitRun so tests can mock them.

function Invoke-BenchKitProcess {
    <#
    .SYNOPSIS
    Starts the command, waits for it (sampling sensors), kills the process tree on
    timeout or when the caller is stopped (Ctrl+C). Returns ExitCode, TimedOut, DurationSec.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][object]$Command,
        [int]$TimeoutSec = 0,
        [AllowNull()][object]$Sensor
    )

    $start = @{
        FilePath               = $Command.FilePath
        ArgumentList           = $Command.Arguments
        WorkingDirectory       = $Command.WorkingDirectory
        RedirectStandardOutput = $Command.OutFile
        RedirectStandardError  = $Command.ErrFile
        NoNewWindow            = $true
        PassThru               = $true
        ErrorAction            = 'Stop'
    }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    if ((Get-BenchKitValue $Command 'OwnConsole' $false)) {
        # A hidden console of its own (CreateNoWindow), no redirection: see Get-BenchKitStepCommand.
        $psi = New-Object -TypeName Diagnostics.ProcessStartInfo
        $psi.FileName = $Command.FilePath
        $psi.Arguments = $Command.Arguments
        $psi.WorkingDirectory = $Command.WorkingDirectory
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $p = [Diagnostics.Process]::Start($psi)
    }
    elseif ((Get-BenchKitValue $Command 'VisibleConsole' $false)) {
        # A visible window of its own, no redirection: the helper writes OutFile and ExitFile.
        if ($Command.ExitFile) { Remove-Item -LiteralPath $Command.ExitFile -Force -ErrorAction SilentlyContinue }
        $p = Start-Process -FilePath $Command.FilePath -ArgumentList $Command.Arguments -WorkingDirectory $Command.WorkingDirectory -PassThru -ErrorAction Stop
    }
    else { $p = Start-Process @start }
    $null = $p.Handle  # Windows PowerShell 5.1 loses ExitCode unless the handle is opened early.
    $timedOut = $false
    $done = $false
    $nextStatus = 30
    try {
        while (-not $p.WaitForExit(2000)) {
            Read-BenchKitSensor -Session $Sensor
            # A heartbeat for the GUI log: tools run hidden, and a first Blender run spends
            # minutes downloading with nothing on screen (seen for real 2026-12-13).
            if ($watch.Elapsed.TotalSeconds -ge $nextStatus) {
                $nextStatus += 30
                $line = Get-BenchKitProcessStatusLine -Path @($Command.OutFile, $Command.ErrFile)
                $label = ([IO.Path]::GetFileName([string]$Command.OutFile)) -replace '\.out\.txt$', ''
                Write-Verbose ('  {0}: still running ({1:N0} s){2}' -f $label, $watch.Elapsed.TotalSeconds, $(if ($line) { ". $line" } else { '' }))
            }
            if ($TimeoutSec -gt 0 -and $watch.Elapsed.TotalSeconds -ge $TimeoutSec) {
                $timedOut = $true
                break
            }
        }
        if (-not $timedOut) { $p.WaitForExit(); $done = $true }
    }
    finally {
        if (-not $done -and -not $p.HasExited) {
            Invoke-BenchKitKillTree -ProcessId $p.Id
            [void]$p.WaitForExit(15000)
        }
    }
    $code = $null
    if ($done) {
        $code = $p.ExitCode
        # conhost does not pass the tool's exit code on; the helper saved it.
        $exitFile = Get-BenchKitValue $Command 'ExitFile' $null
        if ($exitFile) {
            $saved = if (Test-Path -LiteralPath $exitFile) { ([IO.File]::ReadAllText($exitFile)).Trim() } else { '' }
            $code = if ($saved -match '^-?\d+$') { [int]$saved } else { -1 }
        }
    }
    [pscustomobject]@{ ExitCode = $code; TimedOut = $timedOut; DurationSec = [math]::Round($watch.Elapsed.TotalSeconds, 1) }
}

function Get-BenchKitProcessStatusLine {
    <#
    .SYNOPSIS
    The last non-empty line a running tool wrote, from whichever of its log files changed
    last (progress bars redraw with carriage returns, so the last segment wins). Reads
    only the tail and shares the file with the writer. $null when there is nothing.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string[]]$Path = @())

    $files = @($Path | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | ForEach-Object { Get-Item -LiteralPath $_ } |
            Where-Object { $_.Length -gt 0 } | Sort-Object LastWriteTimeUtc -Descending)
    foreach ($f in $files) {
        try {
            $stream = [IO.File]::Open($f.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
            try {
                $take = [int][math]::Min(4096, $stream.Length)
                [void]$stream.Seek(-$take, [IO.SeekOrigin]::End)
                $buffer = New-Object -TypeName byte[] -ArgumentList $take
                $read = $stream.Read($buffer, 0, $take)
                $text = [Text.Encoding]::UTF8.GetString($buffer, 0, $read)
            }
            finally { $stream.Dispose() }
        }
        catch { Write-Verbose "Could not read $($f.Name): $($_.Exception.Message)"; continue }
        $text = $text -replace ([string][char]27 + '\[[0-9;?]*[A-Za-z]'), ''
        $last = @($text -split "[`r`n]+" | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '[A-Za-z0-9]' }) | Select-Object -Last 1
        if ($last) {
            # Drop a progress bar's drawing, keep its numbers ("[=====>   ] 74/76 97%" -> "74/76 97%").
            $last = ($last -replace '\[[^\]]{8,}\]', '' -replace '[^\x20-\x7E]', '' -replace '\s{2,}', ' ').Trim()
            if ($last.Length -gt 140) { $last = $last.Substring(0, 137) + '...' }
            if ($last) { return $last }
        }
    }
    $null
}

function Invoke-BenchKitKillTree {
    # y-cruncher's launcher and cmd /c start both spawn a child, so kill the whole tree.
    [CmdletBinding()]
    param([Parameter(Mandatory)][int]$ProcessId)

    $null = & taskkill.exe /PID $ProcessId /T /F 2>&1
}

function Close-BenchKitToolProcess {
    <#
    .SYNOPSIS
    Closes anything still running from a tool's folder once its step is over, and
    returns the names it closed. Seen for real on 2026-12-13: after the Cinebench step
    ended, Cinebench stayed open and y-cruncher 1b took 42 s instead of 17 s (it got
    48% of the CPU). Refuses folders that are too broad to own (a drive root, Windows).
    #>
    [CmdletBinding()]
    [OutputType([string[]], [object[]], [array])]
    param([Parameter(Mandatory)][string]$ExePath)

    $dir = [IO.Path]::GetDirectoryName($ExePath)
    if (-not $dir) { return @() }
    $dir = $dir.TrimEnd('\', '/')
    $parts = @($dir -split '[\\/]' | Where-Object { $_ })
    $broad = @($env:SystemRoot, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA, $env:APPDATA, $env:USERPROFILE) |
        Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\', '/') }
    if ($parts.Count -lt 2 -or ($broad | Where-Object { $dir -eq $_ -or $dir.StartsWith($env:SystemRoot + '\', [StringComparison]::OrdinalIgnoreCase) })) {
        Write-Verbose "Not closing processes under '$dir': folder too broad."
        return @()
    }
    $prefix = $dir + [IO.Path]::DirectorySeparatorChar
    $left = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
            $path = $null
            try { $path = $_.Path } catch { $path = $null }
            $path -and $path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -and $_.Id -ne $PID
        })
    foreach ($p in $left) { Invoke-BenchKitKillTree -ProcessId $p.Id }
    @($left | ForEach-Object { $_.ProcessName } | Select-Object -Unique)
}

function Invoke-BenchKitWait {
    <#
    .SYNOPSIS
    Waits Seconds while sampling sensors (the idle step). Returns DurationSec.
    #>
    [CmdletBinding()]
    [OutputType([double])]
    param(
        [Parameter(Mandatory)][int]$Seconds,
        [AllowNull()][object]$Sensor
    )

    $watch = [Diagnostics.Stopwatch]::StartNew()
    Read-BenchKitSensor -Session $Sensor -Force
    while ($watch.Elapsed.TotalSeconds -lt $Seconds) {
        Start-Sleep -Milliseconds 1000
        Read-BenchKitSensor -Session $Sensor
    }
    [math]::Round($watch.Elapsed.TotalSeconds, 1)
}

function Get-BenchKitWheaEvent {
    <#
    .SYNOPSIS
    WHEA-Logger events from the System log since a time. Returns Readable ($false
    when the log could not be read) and Events.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][datetime]$Since)

    $events = @()
    try {
        $events = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger'; StartTime = $Since } -ErrorAction Stop)
    }
    catch {
        if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') {
            Write-Warning "Could not read WHEA events from the System log: $($_.Exception.Message)"
            return [pscustomobject]@{ Readable = $false; Events = @() }
        }
    }
    $list = @($events | ForEach-Object {
            $first = if ($_.Message) { ($_.Message -split "`r?`n")[0].Trim() } else { '' }
            [pscustomobject]@{ time = $_.TimeCreated.ToUniversalTime().ToString('o'); id = [int]$_.Id; level = [string]$_.LevelDisplayName; message = $first }
        })
    [pscustomobject]@{ Readable = $true; Events = $list }
}
