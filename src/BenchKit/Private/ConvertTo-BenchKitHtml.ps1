function ConvertTo-BenchKitHtml {
    <#
    .SYNOPSIS
    Renders a result object as one self-contained HTML page (inline CSS, no scripts,
    no external requests). Every value is HTML-encoded.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][object]$Result,
        # Compare-BenchKitBaseline rows; the "vs typical" section is left out when empty.
        [AllowNull()][object[]]$Comparison = @()
    )

    $e = { param($v) if ($null -eq $v) { '-' } else { [Net.WebUtility]::HtmlEncode([string]$v) } }
    $sb = New-Object -TypeName Text.StringBuilder
    $add = { param($s) [void]$sb.AppendLine($s) }
    $row = { param($cells, $tag = 'td') '<tr>' + (($cells | ForEach-Object { "<$tag>$(& $e $_)</$tag>" }) -join '') + '</tr>' }

    $status = [string]$Result.status
    $hw = Get-BenchKitValue $Result 'hardware' $null
    $sensors = Get-BenchKitValue $Result 'sensors' $null
    $whea = Get-BenchKitValue $Result 'whea' $null

    & $add '<!DOCTYPE html><html lang="en"><head><meta charset="utf-8">'
    & $add "<title>BenchKit $(& $e $Result.recipe.name) - $(& $e $status)</title>"
    & $add '<style>body{font-family:Segoe UI,Arial,sans-serif;margin:2rem auto;max-width:960px;color:#1b1b1b;padding:0 1rem}'
    & $add 'h1{margin-bottom:.2rem}h2{border-bottom:1px solid #ddd;padding-bottom:.2rem;margin-top:2rem}'
    & $add 'table{border-collapse:collapse;width:100%}th,td{text-align:left;padding:.35rem .6rem;border-bottom:1px solid #eee;vertical-align:top}'
    & $add '.badge{display:inline-block;padding:.2rem .7rem;border-radius:4px;color:#fff;font-weight:600}'
    & $add '.Pass{background:#1a7f37}.Fail{background:#cf222e}.Incomplete,.Unknown,.Aborted,.Skipped{background:#9a6700}'
    & $add 'pre{white-space:pre-wrap;background:#f6f8fa;padding:.8rem;border-radius:4px}.muted{color:#666}</style></head><body>'

    & $add "<h1>BenchKit: $(& $e $Result.recipe.name) <span class=`"badge $(& $e $status)`">$(& $e $status)</span></h1>"
    & $add "<p class=`"muted`">Class $(& $e $Result.class.id) &middot; started $(& $e $Result.startedAt) &middot; ended $(& $e $Result.endedAt) &middot; BenchKit $(& $e $Result.benchkitVersion)</p>"
    $reasons = @(Get-BenchKitValue $Result 'reasons' @())
    if ($reasons) { & $add ('<ul>' + (($reasons | ForEach-Object { "<li>$(& $e $_)</li>" }) -join '') + '</ul>') }

    & $add '<h2>Hardware</h2><table>'
    if ($hw) {
        foreach ($k in 'CpuName', 'Cores', 'Threads', 'PCores', 'ECores', 'X3D', 'FormFactor', 'GpuName', 'GpuGeneration') {
            & $add (& $row @($k, (Get-BenchKitValue $hw $k $null)))
        }
    }
    & $add '</table>'

    & $add '<h2>Steps</h2><table>'
    & $add (& $row @('Step', 'Status', 'Score', 'Time (s)', 'Peak CPU (C)', 'Peak GPU (C)', 'Notes') 'th')
    foreach ($s in @($Result.steps)) {
        $score = if ($s.score) { '{0} {1}{2}' -f $s.score.value, $s.score.unit, $(if ($s.score.higherIsBetter) { ' (higher is better)' } else { ' (lower is better)' }) } else { $null }
        # Older results have no per-step peaks.
        $cpu = Get-BenchKitValue $s 'peakCpuTempC' $null
        $gpu = Get-BenchKitValue $s 'peakGpuTempC' $null
        $cpu = if ($null -ne $cpu) { $cpu } else { '-' }
        $gpu = if ($null -ne $gpu) { $gpu } else { '-' }
        & $add ("<tr><td>$(& $e $s.name)</td><td><span class=`"badge $(& $e $s.status)`">$(& $e $s.status)</span></td><td>$(& $e $score)</td><td>$(& $e $s.durationSec)</td><td>$(& $e $cpu)</td><td>$(& $e $gpu)</td><td>$(& $e $s.message)</td></tr>")
    }
    & $add '</table>'

    $typical = @($Comparison | Where-Object { $_ })
    if ($typical) {
        & $add '<h2>Your score vs typical</h2><table>'
        & $add (& $row @('Step', 'You', 'Typical (median)', 'Middle half', 'Difference', 'Where you are', 'Verdict', 'Results', 'Notes') 'th')
        foreach ($c in $typical) {
            $range = if ($null -ne $c.P25) { '{0} to {1}' -f $c.P25, $c.P75 } else { $null }
            $diff = if ($null -ne $c.DiffPct) { ('{0:+0.0;-0.0;0.0}' -f [double]$c.DiffPct) + '%' } else { $null }
            & $add (& $row @($c.Step, ('{0} {1}' -f $c.Value, $c.Unit), $c.Median, $range, $diff, $c.Band, $c.Verdict, $c.Samples, $c.Note))
        }
        & $add '</table>'
        $first = $typical[0]
        $when = if ($first.BaselineDate) { ", downloaded $($first.BaselineDate)" } else { '' }
        & $add "<p class=`"muted`">From results other people shared and the maintainer reviewed, for class $(& $e $first.Class)$(& $e $when). A group shows once it has 5 passing results.</p>"
    }

    & $add '<h2>Sensors</h2><table>'
    & $add (& $row @('Source', (Get-BenchKitValue $sensors 'source' $null)))
    & $add (& $row @('Peak CPU temperature (C)', (Get-BenchKitValue $sensors 'peakCpuTempC' $null)))
    & $add (& $row @('Peak GPU temperature (C)', (Get-BenchKitValue $sensors 'peakGpuTempC' $null)))
    $gpu = Get-BenchKitValue $sensors 'gpu' $null
    if ($gpu) {
        foreach ($pair in @(@('peakCoreTempC', 'Peak GPU core temperature (C)'), @('peakHotSpotC', 'Peak GPU hot spot (C)'), @('peakMemoryTempC', 'Peak GPU memory temperature (C)'),
                @('peakPowerW', 'Peak GPU power (W)'), @('peakCoreClockMHz', 'Peak GPU core clock (MHz)'), @('peakLoadPct', 'Peak GPU load (%)'))) {
            $v = Get-BenchKitValue $gpu $pair[0] $null
            if ($null -ne $v) { & $add (& $row @($pair[1], $v)) }
        }
    }
    & $add (& $row @('Lowest % Performance Limit', (Get-BenchKitValue $sensors 'minPerfLimitPct' $null)))
    & $add (& $row @('Samples', (Get-BenchKitValue $sensors 'samples' $null)))
    & $add '</table>'
    foreach ($w in @(Get-BenchKitValue $sensors 'warnings' @())) { & $add "<p class=`"muted`">$(& $e $w)</p>" }

    & $add '<h2>WHEA hardware errors</h2>'
    $events = @(Get-BenchKitValue $whea 'events' @())
    if (-not (Get-BenchKitValue $whea 'readable' $false)) { & $add '<p>The System log could not be read.</p>' }
    elseif (-not $events) { & $add '<p>None logged during the run.</p>' }
    else {
        & $add '<table>'
        & $add (& $row @('Time (UTC)', 'Event id', 'Level', 'Message') 'th')
        foreach ($ev in $events) { & $add (& $row @($ev.time, $ev.id, $ev.level, $ev.message)) }
        & $add '</table>'
    }

    $tweaks = @(Get-BenchKitValue $Result 'tweaks' @())
    if ($tweaks) {
        & $add '<h2>Run tweaks</h2><table>'
        & $add (& $row @('Tweak', 'Status', 'Detail') 'th')
        foreach ($t in $tweaks) { & $add (& $row @($t.id, $t.status, $t.message)) }
        & $add '</table>'
    }

    $bg = Get-BenchKitValue $Result 'background' $null
    if ($bg) {
        $names = { param($k) $v = @(Get-BenchKitValue $bg $k @()); if ($v) { $v -join ', ' } else { 'none' } }
        $load = { param($k) $l = Get-BenchKitValue $bg $k $null; if ($l) { '{0}% CPU, {1} MB RAM' -f $l.cpuPct, $l.ramMB } else { $null } }
        & $add '<h2>Background apps</h2><table>'
        & $add (& $row @('Closed for this run', (& $names 'closed')))
        & $add (& $row @('Would not close', (& $names 'notClosed')))
        & $add (& $row @('Came back by themselves', (& $names 'cameBack')))
        & $add (& $row @('Still closed by BenchKit', (& $names 'stillClosed')))
        & $add (& $row @('User session load before', (& $load 'loadBefore')))
        & $add (& $row @('User session load after', (& $load 'loadAfter')))
        & $add '</table>'
    }

    & $add '<h2>Notes</h2>'
    $notes = [string](Get-BenchKitValue $Result 'notes' '')
    if ($notes) { & $add "<pre>$(& $e $notes)</pre>" } else { & $add '<p class="muted">None. Add some with Set-BenchKitResultNote.</p>' }
    & $add '<p class="muted">BenchKit changes no BIOS, voltage or clock settings. Stress tests can crash an unstable system.</p>'
    & $add '</body></html>'
    $sb.ToString()
}
