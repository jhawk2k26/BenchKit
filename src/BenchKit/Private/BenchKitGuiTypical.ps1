# Report tab "vs typical": Compare-BenchKitBaseline for the picked run, in a runspace of
# its own so a slow download (up to 10 s) never freezes the window and never takes the
# one job slot that runs, installs and tweaks use. The window's timer calls
# Sync-BenchKitGuiTypical. Picking another run while one is loading queues the newest.
# No WPF types here, so this file is testable without a window.

function Request-BenchKitGuiTypical {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Path = '', [switch]$Refresh)

    $gui = $script:BenchKitGui
    if (-not $gui) { return }
    if (-not $Path) {
        $gui.Tables.Typical.Clear()
        Show-BenchKitGuiTypicalText 'Pick a run to see its scores next to what other people with the same hardware class got.'
        return
    }
    if ($gui.Typical) { $gui.TypicalNext = @{ Path = $Path; Refresh = [bool]$Refresh }; return }

    $manifest = Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'BenchKit.psd1'
    $script = 'param($Manifest, $Path, $Refresh) Import-Module -Name $Manifest -ErrorAction Stop; Compare-BenchKitBaseline -Path $Path -Refresh:$Refresh -WarningAction SilentlyContinue'
    $ps = [powershell]::Create()
    [void]$ps.AddScript($script).AddArgument($manifest).AddArgument($Path).AddArgument([bool]$Refresh)
    $gui.Typical = @{ PowerShell = $ps; Path = $Path; Handle = $ps.BeginInvoke() }
    Show-BenchKitGuiTypicalText $(if ($Refresh) { 'Downloading the latest baselines...' } else { 'Loading baselines...' })
}

function Sync-BenchKitGuiTypical {
    # Fills the grid when the lookup has ended, then starts the queued one, if any.
    [CmdletBinding()]
    param()

    $gui = $script:BenchKitGui
    if (-not $gui -or -not $gui.Typical -or -not $gui.Typical.Handle.IsCompleted) { return }
    $t = $gui.Typical
    $gui.Typical = $null
    $rows = @(); $failure = $null
    try { $rows = @($t.PowerShell.EndInvoke($t.Handle)) }
    catch { $failure = $_.Exception.Message }
    finally { $t.PowerShell.Dispose() }

    $next = $gui.TypicalNext
    $gui.TypicalNext = $null
    if ($next) { Request-BenchKitGuiTypical -Path $next.Path -Refresh:$next.Refresh; return }
    Import-BenchKitGuiTypical -Row $rows -Failure $failure
}

function Import-BenchKitGuiTypical {
    # Rows into the grid and one line of status above it.
    [CmdletBinding()]
    param([AllowNull()][object[]]$Row, [AllowNull()][string]$Failure)

    $gui = $script:BenchKitGui
    $gui.Tables.Typical.Clear()
    $rows = @($Row | Where-Object { $_ })
    foreach ($r in $rows) {
        $range = if ($null -ne $r.P25) { '{0} to {1}' -f $r.P25, $r.P75 } else { '' }
        Add-BenchKitGuiRow -Table Typical -Value @{
            Step = $r.Step; Value = ('{0} {1}' -f $r.Value, $r.Unit); Median = $r.Median; Range = $range; DiffPct = $r.DiffPct
            Band = $r.Band; Verdict = $r.Verdict; Samples = $r.Samples; Note = $r.Note
        }
    }
    $text = if ($Failure) { "Could not compare: $Failure" }
    elseif (-not $rows) { 'This run has no scores to compare.' }
    else {
        $first = $rows[0]
        $matched = @($rows | Where-Object { $null -ne $_.Median }).Count
        $from = switch ([string]$first.BaselineSource) {
            'Download' { "downloaded $($first.BaselineDate)" }
            'Cache' { "copy from $($first.BaselineDate)" }
            'StaleCache' { "older copy from $($first.BaselineDate) (could not refresh)" }
            default { 'no baseline data (offline, nothing cached)' }
        }
        '{0} of {1} scores have a baseline for class {2}. Baselines: {3}.' -f $matched, $rows.Count, $first.Class, $from
    }
    Show-BenchKitGuiTypicalText $text
}

function Show-BenchKitGuiTypicalText {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    $box = $script:BenchKitGui.Controls['TypicalText']
    if ($box) { $box.Text = $Text }
}

function Stop-BenchKitGuiTypical {
    # Window closing: drop any lookup still running.
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $gui = $script:BenchKitGui
    if (-not $gui -or -not $gui.Typical) { return }
    if (-not $PSCmdlet.ShouldProcess('vs typical lookup', 'Stop')) { return }
    try { $gui.Typical.PowerShell.Stop(); $gui.Typical.PowerShell.Dispose() } catch { Write-Verbose $_.Exception.Message }
    $gui.Typical = $null
    $gui.TypicalNext = $null
}
