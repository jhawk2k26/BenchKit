function ConvertTo-BenchKitShare {
    <#
    .SYNOPSIS
    Shows the exact sanitized JSON that Share would send for a result. Sends nothing.

    .DESCRIPTION
    The share JSON is built from a whitelist (schema/share.schema.json): CPU and GPU model
    names, core counts, hardware class, recipe, each step's status, score and peak
    temperatures, sensor peaks, the WHEA event count, applied run tweak ids, the number of
    background apps closed and the run's date. Never: notes, messages, file paths, user or
    PC names, serial numbers, addresses, WHEA event text, app names or the time of day.
    The text is checked once more for anything that looks like a path, a name or an
    address, and refused if it does.

    .EXAMPLE
    Get-BenchKitResult -Last 1 | ConvertTo-BenchKitShare

    .EXAMPLE
    ConvertTo-BenchKitShare -Path .\results\20261213-061109.json -AsObject
    #>
    [CmdletBinding()]
    [OutputType([string], [pscustomobject])]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('FullName', 'ResultPath')]
        [object]$Path,

        # The object instead of the JSON text.
        [switch]$AsObject
    )

    process {
        $result = Resolve-BenchKitResult -InputObject $Path
        if ($AsObject) { return (ConvertTo-BenchKitSharePayload -Result $result) }
        ConvertTo-BenchKitShareJson -Result $result -MaxBytes (Get-BenchKitShareConfig).MaxBytes
    }
}
