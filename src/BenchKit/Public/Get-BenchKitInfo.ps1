function Get-BenchKitInfo {
    <#
    .SYNOPSIS
    Returns BenchKit version and folder locations.

    .EXAMPLE
    Get-BenchKitInfo
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $root = Get-BenchKitRoot
    $manifest = Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'BenchKit.psd1'
    $data = Import-PowerShellDataFile -LiteralPath $manifest

    [pscustomobject]@{
        Version           = $data.ModuleVersion
        # A release manifest has no Prerelease key (StrictMode refuses a missing hashtable key).
        Prerelease        = $(if ($data.PrivateData.PSData.ContainsKey('Prerelease')) { $data.PrivateData.PSData['Prerelease'] } else { $null })
        Root              = $root
        DataPath          = Join-Path -Path $root -ChildPath 'data'
        SchemaPath        = Join-Path -Path $root -ChildPath 'schema'
        PowerShellVersion = $PSVersionTable.PSVersion.ToString()
        PowerShellEdition = $PSVersionTable.PSEdition
    }
}
