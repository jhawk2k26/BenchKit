function Get-BenchKitClass {
    <#
    .SYNOPSIS
    Resolves a hardware object to the first matching class profile (data/profiles).
    GenericSafe matches anything, so a class is always returned.

    .EXAMPLE
    Get-BenchKitClass

    .EXAMPLE
    Get-BenchKitHardware | Get-BenchKitClass
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(ValueFromPipeline)]
        [object]$Hardware
    )

    process {
        if (-not $Hardware) { $Hardware = Get-BenchKitHardware }
        $match = Get-BenchKitProfileData | Where-Object { Test-BenchKitProfileMatch -ClassProfile $_ -Hardware $Hardware } | Select-Object -First 1
        if (-not $match) { throw 'No hardware class matched, and generic-safe is missing from data/profiles.' }
        [pscustomobject]@{
            Id       = $match.id
            Name     = $match.name
            Notes    = $match.notes
            Hardware = $Hardware
            Profile  = $match
        }
    }
}
