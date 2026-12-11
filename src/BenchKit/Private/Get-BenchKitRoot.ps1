function Get-BenchKitRoot {
    <#
    .SYNOPSIS
    Returns the repository root (the folder that holds data/, schema/ and src/).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    # Module lives in <root>/src/BenchKit
    $moduleRoot = Split-Path -Path $PSScriptRoot -Parent
    $srcRoot = Split-Path -Path $moduleRoot -Parent
    Split-Path -Path $srcRoot -Parent
}
