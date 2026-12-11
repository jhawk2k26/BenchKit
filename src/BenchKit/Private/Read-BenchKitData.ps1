function Read-BenchKitData {
    <#
    .SYNOPSIS
    Reads a JSON file under <root>/data and returns the parsed object.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    $path = Join-Path -Path (Join-Path -Path (Get-BenchKitRoot) -ChildPath 'data') -ChildPath $RelativePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "BenchKit data file not found: $path"
    }
    Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
}

function Get-BenchKitProfileData {
    <#
    .SYNOPSIS
    Returns every hardware class profile in data/profiles, lowest priority first.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $dir = Join-Path -Path (Get-BenchKitRoot) -ChildPath 'data/profiles'
    Get-ChildItem -LiteralPath $dir -Filter '*.json' -File |
        ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } |
        Sort-Object -Property priority, id
}
