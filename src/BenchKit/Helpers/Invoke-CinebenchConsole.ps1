<#
.SYNOPSIS
Runs Cinebench in this process's own console and saves what it printed to a file.

.DESCRIPTION
Not part of the module (src/BenchKit/Helpers is never dot-sourced). BenchKit starts it with
Windows PowerShell in a hidden console of its own (CreateNoWindow). Cinebench, started with
start "parentconsole" /b /wait as Maxon's docs say, writes its result straight to the
console it attaches to, not to stdout: redirecting it gives an empty file, seen for real on
2026-12-12 while the console window showed "CB 8665.19 (0.00)". So this script reads its
own console screen buffer after Cinebench exits and writes that to OutFile.
Exit code: Cinebench's.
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
& "$env:SystemRoot\System32\cmd.exe" /d /c "`"$batch`""
$code = $LASTEXITCODE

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
# Whatever did reach stdout too, in case a later Cinebench build prints there.
if (Test-Path -LiteralPath $stdout) { $text.Add([IO.File]::ReadAllText($stdout)) }
[IO.File]::WriteAllText($OutFile, ($text -join "`r`n"), (New-Object -TypeName Text.UTF8Encoding -ArgumentList $false))
exit $code
