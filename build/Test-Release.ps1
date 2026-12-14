<#
.SYNOPSIS
Smoke-tests a release zip: extracts it to a temporary folder and, in Windows
PowerShell 5.1 and in PowerShell 7 when present, imports the module from there and
runs a few read-only commands. Throws when any check fails.

.EXAMPLE
.\build\Test-Release.ps1 -Zip .\dist\BenchKit-2.0.0.zip
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Zip,
    [string]$Sha256File
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$zipPath = (Resolve-Path -LiteralPath $Zip).Path
if (-not $Sha256File) { $Sha256File = "$zipPath.sha256" }
if (Test-Path -LiteralPath $Sha256File) {
    $want = ((Get-Content -LiteralPath $Sha256File -Raw) -split '\s+')[0]
    $got = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
    if ($want -ne $got) { throw "SHA256 mismatch: file says $want, zip is $got." }
    Write-Output "sha256 ok: $got"
}

$temp = Join-Path -Path ([IO.Path]::GetTempPath()) -ChildPath ('benchkit-release-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $temp)
    $top = @(Get-ChildItem -LiteralPath $temp)
    if ($top.Count -ne 1 -or -not $top[0].PSIsContainer) { throw "The zip should hold one folder, not: $($top.Name -join ', ')" }
    $app = $top[0].FullName
    foreach ($must in 'BenchKit.cmd', 'BenchKit.ps1', 'README.md', 'LICENSE', 'CHANGELOG.md', 'src/BenchKit/BenchKit.psd1', 'src/BenchKit/Gui/MainWindow.xaml', 'data/config.json', 'data/tools.json', 'data/recipes.json', 'schema/result.schema.json', 'schema/share.schema.json') {
        if (-not (Test-Path -LiteralPath (Join-Path $app $must))) { throw "Missing from the zip: $must" }
    }
    foreach ($mustNot in 'tests', 'server', 'dataset', '.github', 'PLAN.md', 'build', 'tools', 'results', 'state') {
        if (Test-Path -LiteralPath (Join-Path $app $mustNot)) { throw "Should not be in the zip: $mustNot" }
    }
    $cmd = [IO.File]::ReadAllBytes((Join-Path $app 'BenchKit.cmd'))
    $lf = 0; for ($i = 0; $i -lt $cmd.Length; $i++) { if ($cmd[$i] -eq 10 -and ($i -eq 0 -or $cmd[$i - 1] -ne 13)) { $lf++ } }
    if ($lf) { throw 'BenchKit.cmd has LF-only line endings; cmd.exe needs CRLF.' }
    Write-Output "contents ok: $app"

    $probe = @'
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$app = $args[0]
Import-Module -Name (Join-Path $app 'src/BenchKit/BenchKit.psd1') -Force
$info = Get-BenchKitInfo
if ((Resolve-Path $info.Root).Path -ne (Resolve-Path $app).Path) { throw "Root is $($info.Root), expected $app" }
$commands = @(Get-Command -Module BenchKit)
$class = [pscustomobject]@{ Id = 'generic-safe'; Name = 'smoke'; Notes = ''; Hardware = [pscustomobject]@{ CpuName = 'Smoke CPU'; GpuName = 'Smoke GPU'; FormFactor = 'desktop' }; Profile = [pscustomobject]@{ recipeOverrides = $null; tweaks = @() } }
$recipes = @(Get-BenchKitRecipe -Class $class)
if (-not ($recipes.Id -contains 'quick')) { throw 'Get-BenchKitRecipe did not list quick.' }
$help = @(& (Join-Path $app 'BenchKit.ps1') help)
'PowerShell {0} {1}: BenchKit {2}, {3} commands, {4} recipes ({5}), {6} launcher commands' -f $PSVersionTable.PSVersion, $PSVersionTable.PSEdition, $info.Version, $commands.Count, $recipes.Count, ($recipes.Id -join ', '), $help.Count
'@
    $probeFile = Join-Path -Path $temp -ChildPath 'probe.ps1'
    [IO.File]::WriteAllText($probeFile, $probe)
    $shells = @("$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe")
    $pwsh = Get-Command -Name pwsh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($pwsh) { $shells += $pwsh.Source } else { Write-Warning 'pwsh not found: PowerShell 7 not tested.' }
    foreach ($exe in $shells) {
        # A clean module path, as BenchKit.cmd sets it: no modules leak in from the shell that runs this.
        $saved = $env:PSModulePath
        $env:PSModulePath = $null
        try { $out = & $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $probeFile $app 2>&1 }
        finally { $env:PSModulePath = $saved }
        if ($LASTEXITCODE -ne 0) { throw "Smoke test failed in ${exe}: $($out -join ' ')" }
        Write-Output ($out -join ' ')
    }
    $cmdOut = & $env:ComSpec /c "`"$app\BenchKit.cmd`" info 2>&1"
    if ($LASTEXITCODE -ne 0) { throw "BenchKit.cmd info failed: $($cmdOut -join ' ')" }
    Write-Output 'BenchKit.cmd info ok'
}
finally { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
