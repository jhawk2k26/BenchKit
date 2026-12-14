function Get-BenchKitResult {
    <#
    .SYNOPSIS
    Reads saved run results (results/*.json), newest first. Each object carries a
    ResultPath property (not stored in the file).

    .EXAMPLE
    Get-BenchKitResult -Last 5 | Format-Table startedAt, status, @{ n = 'recipe'; e = { $_.recipe.id } }

    .EXAMPLE
    Get-BenchKitResult -Path .\results\20261212-101500.json
    #>
    [CmdletBinding(DefaultParameterSetName = 'List')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Path', ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('FullName', 'ResultPath')]
        [string[]]$Path,

        [Parameter(ParameterSetName = 'List')]
        [ValidateRange(1, 100000)]
        [int]$Last = 0
    )

    process {
        if ($PSCmdlet.ParameterSetName -eq 'Path') {
            foreach ($p in $Path) { Resolve-BenchKitResult -InputObject $p }
            return
        }
        $dir = Get-BenchKitResultsPath
        if (-not (Test-Path -LiteralPath $dir)) { return }
        $files = @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File | Sort-Object Name -Descending)
        if ($Last -gt 0) { $files = @($files | Select-Object -First $Last) }
        foreach ($f in $files) {
            try { Resolve-BenchKitResult -InputObject $f.FullName }
            catch { Write-Warning "Skipping $($f.Name): $($_.Exception.Message)" }
        }
    }
}

function Export-BenchKitReport {
    <#
    .SYNOPSIS
    (Re)writes the self-contained HTML report for a result. By default next to the
    JSON, with the same name. Returns the report path.

    .EXAMPLE
    Get-BenchKitResult -Last 1 | Export-BenchKitReport -Open
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('FullName', 'ResultPath')]
        [object]$Path,

        [string]$OutFile,

        [switch]$Open
    )

    process {
        $result = Resolve-BenchKitResult -InputObject $Path
        $target = $OutFile
        if (-not $target) {
            $src = Get-BenchKitValue $result 'ResultPath' $null
            if (-not $src) { throw 'Give -OutFile, or pass a saved result (a path or Get-BenchKitResult output).' }
            $target = [IO.Path]::ChangeExtension($src, '.html')
        }
        [IO.File]::WriteAllText($target, (ConvertTo-BenchKitHtml -Result $result -Comparison (Get-BenchKitReportBaseline -Result $result)), (New-Object -TypeName Text.UTF8Encoding -ArgumentList $false))
        if ($Open) { Invoke-Item -LiteralPath $target }
        $target
    }
}
