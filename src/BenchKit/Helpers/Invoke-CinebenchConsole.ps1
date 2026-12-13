<#
.SYNOPSIS
Runs Cinebench in this process's own console and saves what it printed to a file.

.DESCRIPTION
Not part of the module (src/BenchKit/Helpers is never dot-sourced). BenchKit starts it with
Windows PowerShell in a hidden console of its own (CreateNoWindow). Cinebench, started with
start "parentconsole" /b /wait as Maxon's docs say, writes its result straight to the
console it attaches to, not to stdout: redirecting it gives an empty file, seen for real on
2026-12-12 while the console window showed "CB 8665.19 (0.00)". So this script reads its
own console screen buffer and writes that to OutFile.
Cinebench stays open after printing its score (seen for real 2026-12-13: BenchKit waited
until John closed the window), so once a "CB <score>" line is on screen this script waits
a few seconds and closes Cinebench itself.
Exit code: Cinebench's, or 0 once a score was printed (closed by this script, or a crash on exit).
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'No output is written')]
param(
    [Parameter(Mandatory)][string]$Exe,
    [Parameter(Mandatory)][string]$TestArguments,
    [Parameter(Mandatory)][string]$OutFile
)

$ErrorActionPreference = 'Stop'
$raw = $Host.UI.RawUI
try { $raw.BufferSize = New-Object -TypeName Management.Automation.Host.Size -ArgumentList 240, 9999 } catch { Write-Verbose "Buffer size kept: $($_.Exception.Message)" }

# A batch file avoids Windows PowerShell 5.1's quoting of native arguments with embedded quotes.
$batch = [IO.Path]::ChangeExtension($OutFile, '.cmd')
$stdout = [IO.Path]::ChangeExtension($OutFile, '.stdout.txt')
$lines = @('@echo off', ('start "parentconsole" /b /wait "{0}" {1} 1>"{2}" 2>&1' -f $Exe, $TestArguments, $stdout), 'exit /b %errorlevel%')
[IO.File]::WriteAllLines($batch, [string[]]$lines, (New-Object -TypeName Text.ASCIIEncoding))

function Read-ConsoleText {
    # Everything on this console's screen buffer so far, one string per line.
    $text = New-Object -TypeName System.Collections.Generic.List[string]
    try {
        $width = $raw.BufferSize.Width
        $last = $raw.CursorPosition.Y
        $cells = $raw.GetBufferContents((New-Object -TypeName Management.Automation.Host.Rectangle -ArgumentList 0, 0, ($width - 1), $last))
        for ($y = 0; $y -le $last; $y++) {
            $chars = New-Object -TypeName char[] -ArgumentList $width
            for ($x = 0; $x -lt $width; $x++) { $chars[$x] = $cells[$y, $x].Character }
            $text.Add((New-Object -TypeName string -ArgumentList (, $chars)).TrimEnd())
        }
    }
    catch { $text.Add("BenchKit could not read the console buffer: $($_.Exception.Message)") }
    , $text
}

# Same console (NoNewWindow), so Cinebench writes to the buffer this script reads.
$cmd = Start-Process -FilePath "$env:SystemRoot\System32\cmd.exe" -ArgumentList ('/d /c ""{0}""' -f $batch) -NoNewWindow -PassThru
$null = $cmd.Handle  # keeps ExitCode readable on Windows PowerShell 5.1
$closed = $false
$note = $null
try {
    while (-not $cmd.WaitForExit(2000)) {
        if (((Read-ConsoleText) -join "`n") -match '(?m)^\s*CB\s+[\d.,]+') {
            # Give it a moment to finish writing, then close it: it would sit there until someone did.
            if (-not $cmd.WaitForExit(5000)) {
                # Everything running from Cinebench's folder. Stop-Process, not taskkill: on
                # Windows PowerShell 5.1 with ErrorActionPreference Stop, taskkill's stderr
                # ("could not be terminated") became a terminating error and this script died
                # with exit 1 before writing OutFile (seen for real 2026-12-13).
                $folder = [IO.Path]::GetDirectoryName($Exe).TrimEnd('\') + '\'
                Get-Process -ErrorAction SilentlyContinue | Where-Object {
                    $path = $null
                    try { $path = $_.Path } catch { $path = $null }
                    $path -and $path.StartsWith($folder, [StringComparison]::OrdinalIgnoreCase)
                } | Stop-Process -Force -ErrorAction SilentlyContinue
                $null = $cmd.WaitForExit(15000)
                $closed = $true
            }
            break
        }
    }
}
catch { $note = "BenchKit hit an error while watching Cinebench: $($_.Exception.Message)" }
$code = if ($closed) { 0 } elseif ($cmd.WaitForExit(30000)) { $cmd.ExitCode } else { 1 }

$text = Read-ConsoleText
if ($note) { $text.Add($note) }
if ($closed) { $text.Add('BenchKit closed Cinebench after it printed its score.') }
elseif ($code -ne 0 -and (($text -join "`n") -match '(?m)^\s*CB\s+[\d.,]+')) {
    # Seen for real 2026-12-13: Cinebench printed "CB 8467.89" and then crashed on its way
    # out (0xC0000005). The score is complete by then, so the step should not fail for it.
    $text.Add("Cinebench exited with code $code after printing its score; the score is kept.")
    $code = 0
}
# Whatever did reach stdout too, in case a later Cinebench build prints there.
if (Test-Path -LiteralPath $stdout) { $text.Add([IO.File]::ReadAllText($stdout)) }
[IO.File]::WriteAllText($OutFile, ($text -join "`r`n"), (New-Object -TypeName Text.UTF8Encoding -ArgumentList $false))
exit $code
