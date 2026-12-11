# The undo store: <root>/state/tweaks.json (gitignored). One entry per applied tweak,
# in the order applied, holding what was there before. Undo walks it in reverse.

function Get-BenchKitTweakStorePath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    Join-Path -Path (Join-Path -Path (Get-BenchKitRoot) -ChildPath 'state') -ChildPath 'tweaks.json'
}

function Read-BenchKitTweakStore {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $path = Get-BenchKitTweakStorePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return }
    $data = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    $data.entries | Where-Object { $_ }
}

function Write-BenchKitTweakStore {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Entries
    )

    $path = Get-BenchKitTweakStorePath
    if (-not $PSCmdlet.ShouldProcess($path, 'Write tweak undo store')) { return }
    $dir = Split-Path -Path $path -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    $json = [pscustomobject]@{ schemaVersion = 1; entries = @($Entries) } | ConvertTo-Json -Depth 8
    # Write to a temp file then move, so a crash mid-write never loses the undo data.
    $tmp = "$path.tmp"
    [IO.File]::WriteAllText($tmp, $json, (New-Object -TypeName Text.UTF8Encoding -ArgumentList $false))
    Move-Item -LiteralPath $tmp -Destination $path -Force
}

function Get-BenchKitTweakCatalog {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    (Read-BenchKitData -RelativePath 'tweaks.json').tweaks
}
