# The background-app part of a run: close the picked apps before it, record what was
# closed and the session load before and after, and ask what to do once it is over.

function Close-BenchKitRunBackground {
    <#
    .SYNOPSIS
    Measures the session, closes the apps (the picked Ids, or every High and Medium impact
    app when none are given), rescans for apps that came back by themselves, measures
    again. Returns the result's background block (names only, no paths).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [object]$Class,
        [string[]]$Id
    )

    $cfg = Get-BenchKitBackgroundConfig
    $before = Measure-BenchKitBackground -Class $Class
    foreach ($w in $before.Busy) { Write-Warning $w }
    if (-not $Id) { $Id = @($before.Apps | Where-Object { $_.Suggested } | ForEach-Object { $_.Id }) }
    $rows = @()
    if ($Id) { $rows = @(Stop-BenchKitBackgroundApp -Id $Id -Class $Class -Confirm:$false) }
    foreach ($r in $rows) { Write-Verbose ('Background app {0}: {1}. {2}' -f $r.Name, $r.Status, $r.Message) }
    $closed = @($rows | Where-Object { $_.Status -in 'Closed', 'Killed' })

    $cameBack = @()
    if ($closed) {
        Start-Sleep -Seconds ([int]$cfg.comeBackWaitSec)
        $again = Measure-BenchKitBackground -Class $Class -NoSample -AllOther
        $cameBack = @($again.Apps | Where-Object { $closed.Id -contains $_.Id } | ForEach-Object { $_.Name })
        foreach ($n in $cameBack) { Write-Warning "$n came back by itself (an updater, a watchdog or its own service started it). BenchKit leaves it running; expect it in the scores." }
    }
    $after = if ($closed) { (Measure-BenchKitBackground -Class $Class).Session } else { $before.Session }
    Get-BenchKitBackgroundBlock -Closed @($closed | ForEach-Object { $_.Name }) -NotClosed @($rows | Where-Object { $_.Status -notin 'Closed', 'Killed' } | ForEach-Object { $_.Name }) -CameBack $cameBack -Before $before.Session -After $after
}

function Get-BenchKitBackgroundBlock {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyCollection()][string[]]$Closed = @(),
        [AllowEmptyCollection()][string[]]$NotClosed = @(),
        [AllowEmptyCollection()][string[]]$CameBack = @(),
        [AllowNull()][object]$Before,
        [AllowNull()][object]$After
    )

    [pscustomobject][ordered]@{
        closed      = @($Closed)
        notClosed   = @($NotClosed)
        cameBack    = @($CameBack)
        stillClosed = @(Read-BenchKitBackgroundStore | ForEach-Object { [string]$_.name })
        loadBefore  = $Before
        loadAfter   = $After
    }
}

function Read-BenchKitBackgroundChoice {
    <#
    .SYNOPSIS
    The console question after a run: Restart, KeepOff or Again. Kept apart so tests can mock it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string[]]$Name)

    $choices = [Management.Automation.Host.ChoiceDescription[]]@(
        (New-Object -TypeName Management.Automation.Host.ChoiceDescription -ArgumentList '&Restart them', 'Start them again now, as the normal user.'),
        (New-Object -TypeName Management.Automation.Host.ChoiceDescription -ArgumentList '&Keep them off', 'Leave them closed until you restart them or Windows restarts. Nothing is disabled.'),
        (New-Object -TypeName Management.Automation.Host.ChoiceDescription -ArgumentList 'Run &again', 'Same recipe, apps still closed.')
    )
    $pick = $Host.UI.PromptForChoice('Background apps', ("BenchKit closed: {0}. What now?" -f ($Name -join ', ')), $choices, 0)
    @('Restart', 'KeepOff', 'Again')[$pick]
}

function Test-BenchKitInteractive {
    # True in a console a person can answer; false in the GUI's job runspace or a scheduled run.
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    [Environment]::UserInteractive -and $Host.Name -eq 'ConsoleHost' -and -not ([Environment]::GetCommandLineArgs() -match '^-NonI')
}
