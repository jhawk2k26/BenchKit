<#
.SYNOPSIS
Builds dist/BenchKit-<version>.zip and its .sha256 from a commit (default HEAD).

.DESCRIPTION
The zip is made with git archive, so it holds exactly what is committed (nothing
untracked or ignored) with the line endings .gitattributes sets, whatever is in the
working folder. Everything sits under one folder, BenchKit-<version>/. Only what a user
needs goes in: BenchKit.cmd, BenchKit.ps1, src/, data/, schema/, docs/, README.md,
LICENSE, CHANGELOG.md. No tests, server code, dataset or CI files.

The version comes from src/BenchKit/BenchKit.psd1 at that commit. The .sha256 file is
"<hash>  <zip name>", the format sha256sum -c reads.

.EXAMPLE
.\build\Build-Release.ps1

.EXAMPLE
.\build\Build-Release.ps1 -Ref v2.0.0 -OutDir C:\temp\dist
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$Ref = 'HEAD',
    [string]$OutDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = Split-Path -Path $PSScriptRoot -Parent
if (-not $OutDir) { $OutDir = Join-Path -Path $root -ChildPath 'dist' }
$include = @('BenchKit.cmd', 'BenchKit.ps1', 'src', 'data', 'schema', 'docs', 'README.md', 'LICENSE', 'CHANGELOG.md')

function Invoke-Git {
    # Runs git in the repository; throws with its output when it fails.
    param([Parameter(Mandatory)][string[]]$Arguments)
    $out = & git -C $root @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "git $($Arguments -join ' ') failed: $($out -join ' ')" }
    $out
}

$commit = [string](Invoke-Git -Arguments @('rev-parse', '--verify', "$Ref^{commit}"))
$manifestText = (Invoke-Git -Arguments @('show', "${commit}:src/BenchKit/BenchKit.psd1")) -join "`n"
if ($manifestText -notmatch "ModuleVersion\s*=\s*'([0-9]+\.[0-9]+\.[0-9]+)'") { throw 'No ModuleVersion in src/BenchKit/BenchKit.psd1.' }
$version = $Matches[1]
if ($manifestText -match "Prerelease\s*=\s*'([^']+)'") { $version = "$version-$($Matches[1])" }
$changelog = (Invoke-Git -Arguments @('show', "${commit}:CHANGELOG.md")) -join "`n"
if ($changelog -notmatch "(?m)^## \[?$([regex]::Escape($version))\]?\b") { Write-Warning "CHANGELOG.md has no '## $version' section." }
if (Invoke-Git -Arguments @('status', '--porcelain', '--untracked-files=no')) { Write-Warning "The working folder has uncommitted changes; they are NOT in the zip (it is built from $Ref, $($commit.Substring(0, 7)))." }

$name = "BenchKit-$version"
$zip = Join-Path -Path $OutDir -ChildPath "$name.zip"
$sumFile = "$zip.sha256"
if (-not $PSCmdlet.ShouldProcess($zip, "Build from $Ref ($($commit.Substring(0, 7)))")) { return }
if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
foreach ($f in $zip, $sumFile) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } }

Invoke-Git -Arguments (@('-c', 'core.autocrlf=false', 'archive', '--format=zip', '-9', "--prefix=$name/", '-o', $zip, $commit, '--') + $include) | Out-Null
$hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
[IO.File]::WriteAllText($sumFile, "$hash  $name.zip`n", (New-Object -TypeName Text.UTF8Encoding -ArgumentList $false))

[pscustomobject]@{
    Version = $version
    Commit  = $commit
    Zip     = $zip
    Bytes   = (Get-Item -LiteralPath $zip).Length
    Sha256  = $hash
}
