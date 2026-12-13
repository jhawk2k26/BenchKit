function Compare-BenchKitBaseline {
    <#
    .SYNOPSIS
    Your score vs typical: each scored step of a result next to the public baseline
    for the same hardware class, recipe and step (median and middle half of shared,
    reviewed results, only groups with at least 5 of them).

    .DESCRIPTION
    Downloads baselines.json (data/config.json share.baselinesUrl, or the
    BENCHKIT_BASELINES_URL environment variable) at most once a day and caches it in
    state/baselines.json. This is a plain download: nothing about you or your result
    is sent. When it cannot be downloaded the cached copy is used; with no copy every
    row says No data. Never fails a run.

    Matching: the same class, recipe and step first; else the same class and step in
    another recipe with the same unit and direction (the group with the most results).
    The class is the only hardware key the baselines have. Verdict follows the metric's
    direction (Cinebench points: higher is better; y-cruncher seconds: lower is better):
    inside the middle half is Typical. Band is the quarter of the shared results your
    value falls in, best quarter first.

    .EXAMPLE
    Get-BenchKitResult -Last 1 | Compare-BenchKitBaseline | Format-Table Step, Value, Median, DiffPct, Band, Verdict, Samples

    .EXAMPLE
    Compare-BenchKitBaseline -Path .\results\20261212-101500.json -Refresh
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('Path', 'FullName', 'ResultPath')]
        [object]$Result,

        # Download now even when the cached copy is less than a day old.
        [switch]$Refresh,

        # Never download; use the cached copy however old.
        [switch]$Offline
    )

    begin { $base = $null }
    process {
        $r = Resolve-BenchKitResult -InputObject $Result
        if (-not $base) { $base = Get-BenchKitBaseline -Refresh:$Refresh -Offline:$Offline }
        $data = $base.Data
        $list = @(); $waiting = @(); $min = 5
        if ($data) {
            $list = @(Get-BenchKitValue $data 'baselines' @() | Where-Object { $_ })
            $waiting = @(Get-BenchKitValue $data 'waiting' @() | Where-Object { $_ })
            $min = [math]::Max(5, [int](Get-BenchKitValue $data 'minSamples' 5))
        }
        elseif ($base.Message) { Write-Warning $base.Message }
        $class = [string](Get-BenchKitValue (Get-BenchKitValue $r 'class' $null) 'id' '')
        $recipe = [string](Get-BenchKitValue (Get-BenchKitValue $r 'recipe' $null) 'id' '')
        $overridden = [bool](Get-BenchKitValue (Get-BenchKitValue $r 'recipe' $null) 'overridden' $false)
        $date = if ($base.FetchedAt) { $base.FetchedAt.ToString('yyyy-MM-dd HH:mm') + ' UTC' } else { $null }

        foreach ($s in @(Get-BenchKitValue $r 'steps' @())) {
            $score = Get-BenchKitValue $s 'score' $null
            $value = Get-BenchKitValue $score 'value' $null
            if ($null -eq $score -or $null -eq $value) { continue }
            $value = [double]$value
            $unit = [string](Get-BenchKitValue $score 'unit' '')
            $hib = [bool](Get-BenchKitValue $score 'higherIsBetter' $true)
            $fits = { param($b) [string]$b.class -eq $class -and [string]$b.step -eq $s.id -and [string]$b.unit -eq $unit -and [bool]$b.higherIsBetter -eq $hib -and [int]$b.n -ge $min }
            $match = 'Exact'
            $b = $list | Where-Object { [string]$_.recipe -eq $recipe -and (& $fits $_) } | Select-Object -First 1
            if (-not $b) {
                $b = $list | Where-Object { & $fits $_ } | Sort-Object -Property { [int]$_.n } -Descending | Select-Object -First 1
                if ($b) { $match = "Recipe $($b.recipe)" }
            }
            $notes = New-Object -TypeName System.Collections.Generic.List[string]
            if ($overridden) { $notes.Add('Your recipe was changed; baselines count only unchanged recipes.') }
            if ([string](Get-BenchKitValue $s 'status' '') -ne 'Pass') { $notes.Add('This step did not pass.') }
            $row = [ordered]@{
                Step = [string]$s.id; Tool = Get-BenchKitValue $s 'tool' $null; Unit = $unit; HigherIsBetter = $hib; Value = $value
                Median = $null; P25 = $null; P75 = $null; Samples = $null; DiffPct = $null; Band = $null; Verdict = 'No data'; Match = $null
                Class = $class; Recipe = $recipe; Note = ''; BaselineSource = $base.Source; BaselineDate = $date
            }
            if ($b) {
                $med = [double]$b.median; $p25 = [double]$b.p25; $p75 = [double]$b.p75
                $row.Median = $med; $row.P25 = $p25; $row.P75 = $p75; $row.Samples = [int]$b.n; $row.Match = $match
                if ($med -ne 0) { $row.DiffPct = [math]::Round(100 * ($value - $med) / [math]::Abs($med), 1) }
                # Flip lower-is-better metrics so "bigger is better" holds for the checks below.
                $v = if ($hib) { $value } else { - $value }
                $lo = if ($hib) { $p25 } else { - $p75 }
                $mid = if ($hib) { $med } else { - $med }
                $hi = if ($hib) { $p75 } else { - $p25 }
                $row.Band = if ($v -ge $hi) { 'Top 25%' } elseif ($v -ge $mid) { 'Upper middle' } elseif ($v -ge $lo) { 'Lower middle' } else { 'Bottom 25%' }
                $row.Verdict = if ($v -gt $hi) { 'Better than typical' } elseif ($v -lt $lo) { 'Worse than typical' } else { 'Typical' }
                if ($match -ne 'Exact') { $notes.Add("No baseline for recipe $recipe yet; compared with the same step in recipe $($b.recipe).") }
            }
            elseif ($data) {
                $w = $waiting | Where-Object { [string]$_.class -eq $class -and [string]$_.recipe -eq $recipe -and [string]$_.step -eq $s.id } | Select-Object -First 1
                $notes.Add($(if ($w) { "Not enough shared results yet: $([int]$w.n) of $min for $class." } else { "No shared results yet for $class / $recipe / $($s.id)." }))
            }
            else { $notes.Add($base.Message) }
            $row.Note = ($notes -join ' ')
            [pscustomobject]$row
        }
    }
}
