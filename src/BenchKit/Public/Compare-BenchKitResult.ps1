function Compare-BenchKitResult {
    <#
    .SYNOPSIS
    Diffs two results (before and after a change): every step score, peak
    temperatures and overall status. Verdict is Better, Worse or Same, using each
    metric's direction (Cinebench points up, y-cruncher seconds down, temps down).

    .PARAMETER Tolerance
    Percent change treated as noise (Same). Default 2.

    .EXAMPLE
    Compare-BenchKitResult -Reference .\results\20261210-200000.json -Difference .\results\20261212-101500.json

    .EXAMPLE
    $r = Get-BenchKitResult -Last 2; Compare-BenchKitResult $r[1] $r[0] | Format-Table
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, Position = 0)][object]$Reference,
        [Parameter(Mandatory, Position = 1)][object]$Difference,
        [ValidateRange(0, 100)][double]$Tolerance = 2
    )

    $a = Resolve-BenchKitResult -InputObject $Reference
    $b = Resolve-BenchKitResult -InputObject $Difference
    $tol = $Tolerance
    if ($a.recipe.id -ne $b.recipe.id) { Write-Warning "Different recipes: '$($a.recipe.id)' vs '$($b.recipe.id)'. Step settings may not match." }
    $cpuA = Get-BenchKitValue $a.hardware 'CpuName' $null
    $cpuB = Get-BenchKitValue $b.hardware 'CpuName' $null
    if ($cpuA -ne $cpuB) { Write-Warning "Different CPUs: '$cpuA' vs '$cpuB'." }

    $row = {
        param($metric, $unit, $ra, $rb, $higherIsBetter)
        $delta = $null; $pct = $null; $verdict = 'n/a'
        if ($null -ne $ra -and $null -ne $rb) {
            $delta = [math]::Round([double]$rb - [double]$ra, 2)
            if ([double]$ra -ne 0) { $pct = [math]::Round(100 * $delta / [math]::Abs([double]$ra), 2) }
            $gain = if ($higherIsBetter) { $delta } else { - $delta }
            $verdict = if ($null -ne $pct -and [math]::Abs($pct) -le $tol) { 'Same' } elseif ($gain -gt 0) { 'Better' } elseif ($gain -lt 0) { 'Worse' } else { 'Same' }
        }
        [pscustomobject]@{ Metric = $metric; Unit = $unit; Reference = $ra; Difference = $rb; Delta = $delta; DeltaPct = $pct; Verdict = $verdict }
    }

    $ids = New-Object -TypeName System.Collections.Generic.List[string]
    foreach ($s in @($a.steps) + @($b.steps)) { if ($s -and -not $ids.Contains($s.id)) { $ids.Add($s.id) } }
    foreach ($id in $ids) {
        $sa = @($a.steps | Where-Object { $_.id -eq $id })[0]
        $sb = @($b.steps | Where-Object { $_.id -eq $id })[0]
        $scoreA = Get-BenchKitValue $sa 'score' $null
        $scoreB = Get-BenchKitValue $sb 'score' $null
        $proto = if ($scoreA) { $scoreA } else { $scoreB }
        if ($proto) {
            & $row $id $proto.unit (Get-BenchKitValue $scoreA 'value' $null) (Get-BenchKitValue $scoreB 'value' $null) ([bool]$proto.higherIsBetter)
        }
        else {
            [pscustomobject]@{ Metric = $id; Unit = 'status'; Reference = (Get-BenchKitValue $sa 'status' $null); Difference = (Get-BenchKitValue $sb 'status' $null); Delta = $null; DeltaPct = $null; Verdict = 'n/a' }
        }
    }
    & $row 'peak CPU temp' 'C' (Get-BenchKitValue $a.sensors 'peakCpuTempC' $null) (Get-BenchKitValue $b.sensors 'peakCpuTempC' $null) $false
    & $row 'peak GPU temp' 'C' (Get-BenchKitValue $a.sensors 'peakGpuTempC' $null) (Get-BenchKitValue $b.sensors 'peakGpuTempC' $null) $false
    $gpuA = Get-BenchKitValue $a.sensors 'gpu' $null
    $gpuB = Get-BenchKitValue $b.sensors 'gpu' $null
    if ($gpuA -or $gpuB) {
        & $row 'peak GPU hot spot' 'C' (Get-BenchKitValue $gpuA 'peakHotSpotC' $null) (Get-BenchKitValue $gpuB 'peakHotSpotC' $null) $false
        & $row 'peak GPU power' 'W' (Get-BenchKitValue $gpuA 'peakPowerW' $null) (Get-BenchKitValue $gpuB 'peakPowerW' $null) $false
    }
    [pscustomobject]@{ Metric = 'status'; Unit = ''; Reference = $a.status; Difference = $b.status; Delta = $null; DeltaPct = $null; Verdict = 'n/a' }
}
