function Get-BenchKitTool {
    <#
    .SYNOPSIS
    Lists the tools in data/tools.json with their install status.

    .PARAMETER Id
    Only these tool ids.

    .PARAMETER Recommended
    Only tools marked recommended (the pre-checked set).

    .PARAMETER NoStatus
    Skip detection (fast; Installed is $null).

    .EXAMPLE
    Get-BenchKitTool | Format-Table Id, Name, Installed, Recommended
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string[]]$Id,
        [switch]$Recommended,
        [switch]$NoStatus
    )

    $tools = @((Read-BenchKitData -RelativePath 'tools.json').tools)
    if ($Id) {
        foreach ($missing in @($Id | Where-Object { $tools.id -notcontains $_ })) {
            Write-Error "Unknown tool id '$missing'. Known ids: $($tools.id -join ', ')"
        }
        $tools = @($tools | Where-Object { $Id -contains $_.id })
    }
    if ($Recommended) { $tools = @($tools | Where-Object { $_.recommended }) }

    foreach ($tool in $tools) {
        $status = if ($NoStatus) { [pscustomobject]@{ Installed = $null; Path = $null } } else { Test-BenchKitToolInstalled -Tool $tool }
        [pscustomobject]@{
            Id            = $tool.id
            Name          = $tool.name
            Category      = $tool.category
            Source        = $tool.source
            Recommended   = [bool]$tool.recommended
            Automatable   = [bool]$tool.automatable
            License       = $tool.license
            CommercialUse = $tool.commercialUse
            Installed     = $status.Installed
            Path          = $status.Path
            Definition    = $tool
        }
    }
}
