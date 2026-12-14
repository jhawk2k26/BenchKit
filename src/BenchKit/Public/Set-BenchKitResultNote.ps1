function Set-BenchKitResultNote {
    <#
    .SYNOPSIS
    Replaces (or with -Append, adds to) the free-text notes of a saved result, then
    rewrites its HTML report. Supports -WhatIf.

    .EXAMPLE
    Set-BenchKitResultNote -Path .\results\20261212-101500.json -Notes 'PBO off, 3200 MT/s XMP'

    .EXAMPLE
    Get-BenchKitResult -Last 1 | Set-BenchKitResultNote -Notes 'Room was 27 C' -Append
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, ValueFromPipelineByPropertyName)]
        [Alias('FullName', 'ResultPath')]
        [string]$Path,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Notes,

        [switch]$Append
    )

    process {
        $result = Resolve-BenchKitResult -InputObject $Path
        $file = $result.ResultPath
        $old = [string](Get-BenchKitValue $result 'notes' '')
        $new = if ($Append -and $old) { $old + [Environment]::NewLine + $Notes } else { $Notes }
        if (-not $PSCmdlet.ShouldProcess($file, 'Update notes and rewrite the HTML report')) { return }

        $result.PSObject.Properties.Remove('ResultPath')
        if ($result.PSObject.Properties['notes']) { $result.notes = $new } else { $result | Add-Member -NotePropertyName notes -NotePropertyValue $new }
        Save-BenchKitResult -Result $result -Path $file | Out-Null
        $html = [IO.Path]::ChangeExtension($file, '.html')
        [IO.File]::WriteAllText($html, (ConvertTo-BenchKitHtml -Result $result -Comparison (Get-BenchKitReportBaseline -Result $result -Offline)), (New-Object -TypeName Text.UTF8Encoding -ArgumentList $false))
        $result | Add-Member -NotePropertyName ResultPath -NotePropertyValue $file -PassThru
    }
}
