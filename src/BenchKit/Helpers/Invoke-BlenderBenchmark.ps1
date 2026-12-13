<#
.SYNOPSIS
Runs the Blender Benchmark launcher CLI end to end and saves its JSON result to a file.

.DESCRIPTION
Not part of the module (src/BenchKit/Helpers is never dot-sourced). BenchKit starts it with
Windows PowerShell for a "blender" recipe step, with stdout and stderr redirected to the
step log. It runs, in order:
  benchmark-launcher-cli blender download <Version>
  benchmark-launcher-cli scenes download --blender-version <Version> <Scenes...>
  benchmark-launcher-cli benchmark <Scenes...> --blender-version <Version> --device-type <Device> --json
The first two download Blender (about 400 MB) and the scenes (about 500 MB) from
opendata.blender.org into CacheDir the first time, nothing after that. Checked for real on
2026-12-13 (launcher 3.3.0, Blender 4.5.0, RTX 5080: about 2 minutes for the three scenes). Only the benchmark's stdout goes to JsonFile; everything else goes to the log.
Device "auto" picks OPTIX for NVIDIA, HIP for AMD Radeon, ONEAPI for Intel Arc, else CPU.
Exit code: the first launcher command that failed, else 0.
#>
param(
    [Parameter(Mandatory)][string]$Exe,
    [Parameter(Mandatory)][string]$Version,
    [Parameter(Mandatory)][string]$Device,
    [Parameter(Mandatory)][string]$Scenes,
    [Parameter(Mandatory)][string]$JsonFile,
    # The launcher keeps Blender and scenes under %LOCALAPPDATA%\blender-benchmark-launcher;
    # pointing LOCALAPPDATA here (this process only) gives BenchKit its own cache.
    [string]$CacheDir
)

if ($CacheDir) {
    if (-not (Test-Path -LiteralPath $CacheDir)) { [void](New-Item -ItemType Directory -Path $CacheDir -Force) }
    $env:LOCALAPPDATA = $CacheDir
}

# Not 'Stop': Windows PowerShell 5.1 turns a native tool's stderr lines into errors under 2>&1.
$ErrorActionPreference = 'Continue'
$sceneList = @($Scenes -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })

if ($Device -eq 'auto') {
    $names = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue | ForEach-Object { [string]$_.Name })
    $Device = if ($names -match 'NVIDIA') { 'OPTIX' } elseif ($names -match 'Radeon|AMD') { 'HIP' } elseif ($names -match 'Intel.*Arc') { 'ONEAPI' } else { 'CPU' }
    [Console]::Out.WriteLine("Device auto-picked: $Device (GPUs: $($names -join '; '))")
}

function Invoke-Launcher {
    # Writes the launcher's output to this script's stdout (the step log), or only its
    # stdout to StdoutFile. Leaves the exit code in $LASTEXITCODE.
    param([string]$Launcher, [string[]]$Arguments, [string]$StdoutFile)

    [Console]::Out.WriteLine('> benchmark-launcher-cli ' + ($Arguments -join ' '))
    if ($StdoutFile) { & $Launcher @Arguments | Set-Content -LiteralPath $StdoutFile -Encoding UTF8 }
    else { & $Launcher @Arguments 2>&1 | ForEach-Object { [Console]::Out.WriteLine("$_") } }
}

Invoke-Launcher -Launcher $Exe -Arguments @('blender', 'download', $Version)
if ($LASTEXITCODE -ne 0) { [Console]::Out.WriteLine("Blender $Version download failed (exit $LASTEXITCODE)."); exit $LASTEXITCODE }

Invoke-Launcher -Launcher $Exe -Arguments (@('scenes', 'download', '--blender-version', $Version) + $sceneList)
if ($LASTEXITCODE -ne 0) { [Console]::Out.WriteLine("Scene download failed (exit $LASTEXITCODE)."); exit $LASTEXITCODE }

Invoke-Launcher -Launcher $Exe -Arguments (@('benchmark') + $sceneList + @('--blender-version', $Version, '--device-type', $Device, '--json')) -StdoutFile $JsonFile
$code = $LASTEXITCODE
if (Test-Path -LiteralPath $JsonFile) { Get-Content -LiteralPath $JsonFile | ForEach-Object { [Console]::Out.WriteLine($_) } }
if ($code -ne 0) { [Console]::Out.WriteLine("Benchmark failed (exit $code).") }
exit $code
