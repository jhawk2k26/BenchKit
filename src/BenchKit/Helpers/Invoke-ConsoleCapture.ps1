<#
.SYNOPSIS
Runs a console tool in this visible window and saves what it printed to a file.

.DESCRIPTION
Not part of the module (src/BenchKit/Helpers is never dot-sourced). BenchKit starts it as
conhost.exe powershell.exe -File <this>, so the tool runs in a classic console window the
person can watch (John asked to see y-cruncher, 2026-12-13). conhost is named on purpose:
Windows Terminal's console has no scrollback to read back. Redirecting the tool's output
would hide it, so this script reads its own console screen buffer when the tool exits.
Writes OutFile (the console text) and ExitFile (the tool's exit code), because conhost
does not hand the exit code back. Exit code: the tool's.
#>
param(
    [Parameter(Mandatory)][string]$Exe,
    # The tool's arguments as UTF-8 Base64, so quoted paths survive conhost and -File parsing.
    [Parameter(Mandatory)][string]$ArgumentsBase64,
    [Parameter(Mandatory)][string]$OutFile,
    [Parameter(Mandatory)][string]$ExitFile,
    [string]$Title = 'BenchKit'
)

$ErrorActionPreference = 'Stop'
$raw = $Host.UI.RawUI
try { $raw.WindowTitle = $Title } catch { Write-Verbose "Title kept: $($_.Exception.Message)" }
try { $raw.BufferSize = New-Object -TypeName Management.Automation.Host.Size -ArgumentList 240, 9999 } catch { Write-Verbose "Buffer size kept: $($_.Exception.Message)" }
$arguments = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($ArgumentsBase64))

# A batch file avoids Windows PowerShell 5.1's quoting of native arguments with embedded quotes.
$batch = [IO.Path]::ChangeExtension($OutFile, '.cmd')
[IO.File]::WriteAllLines($batch, [string[]]@('@echo off', ('"{0}" {1}' -f $Exe, $arguments), 'exit /b %errorlevel%'), (New-Object -TypeName Text.ASCIIEncoding))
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
$utf8 = New-Object -TypeName Text.UTF8Encoding -ArgumentList $false
[IO.File]::WriteAllText($OutFile, ($text -join "`r`n"), $utf8)
[IO.File]::WriteAllText($ExitFile, [string]$code, $utf8)
exit $code
