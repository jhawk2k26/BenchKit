# Wires the window's controls to Invoke-BenchKitGuiCommand, the one place that says
# which control does what. Handlers take the control's name from the sender, so they
# need no closures and stay inside the module's scope.

function Invoke-BenchKitGuiCommand {
    <#
    .SYNOPSIS
    Runs the action behind a control, by control name. Errors go to the log, never
    out of an event handler (an escaped exception would close the window).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    $gui = $script:BenchKitGui
    try {
        switch ($Name) {
            'ToolsRefresh' { Invoke-BenchKitGuiRefresh -What Tools }
            'ToolsSelectRecommended' { foreach ($v in $gui.Tables.Tools.DefaultView) { $v['Selected'] = ($v['Recommended'] -eq 'Yes' -and $v['Installed'] -ne 'Yes' -and $v['Source'] -ne 'detect') } }
            'ToolsSelectNone' { foreach ($v in $gui.Tables.Tools.DefaultView) { $v['Selected'] = $false } }
            'ToolsPreview' { Invoke-BenchKitGuiInstall -Preview }
            'ToolsInstall' { Invoke-BenchKitGuiInstall }
            'TweaksRefresh' { Invoke-BenchKitGuiRefresh -What Tweaks }
            'TweaksScope' { Invoke-BenchKitGuiRefresh -What Tweaks }
            'TweaksAll' { Invoke-BenchKitGuiRefresh -What Tweaks }
            'TweaksPreview' { Invoke-BenchKitGuiTweak -Preview }
            'TweaksApply' { Invoke-BenchKitGuiTweak }
            'TweaksUndo' { Invoke-BenchKitGuiUndo }
            'TweaksUndoAll' { Invoke-BenchKitGuiUndo -All }
            'TweaksRestorePoint' { Invoke-BenchKitGuiRestorePoint }
            'RunRecipe' { Show-BenchKitGuiRecipe }
            'RunPreview' { Invoke-BenchKitGuiRun -Preview }
            'RunStart' { Invoke-BenchKitGuiRun }
            'StopButton' { Request-BenchKitGuiJobStop }
            'ReportRefresh' { Invoke-BenchKitGuiRefresh -What Results }
            'ReportGrid' { Invoke-BenchKitGuiReport -Action Select; Invoke-BenchKitGuiShare -Action Select; Request-BenchKitGuiTypical -Path ([string](@(Get-BenchKitGuiSelectedResult) | Select-Object -Last 1)) }
            'TypicalRefresh' { Request-BenchKitGuiTypical -Path ([string](@(Get-BenchKitGuiSelectedResult) | Select-Object -Last 1)) -Refresh }
            'ReportOpen' { Invoke-BenchKitGuiReport -Action Open }
            'ReportSaveAs' { Invoke-BenchKitGuiReport -Action SaveAs }
            'ReportOpenFolder' { Invoke-BenchKitGuiReport -Action Folder }
            'ReportSaveNote' { Invoke-BenchKitGuiReport -Action Note }
            'ReportCompare' { Invoke-BenchKitGuiReport -Action Compare }
            'BackgroundScan' { Invoke-BenchKitGuiBackground -Action Scan }
            'BackgroundPreview' { Invoke-BenchKitGuiBackground -Action Preview }
            'BackgroundClose' { Invoke-BenchKitGuiBackground -Action Close }
            'BackgroundKill' { Invoke-BenchKitGuiBackground -Action Kill }
            'BackgroundRestore' { Invoke-BenchKitGuiBackground -Action Restore }
            'AfterRestart' { Invoke-BenchKitGuiBackground -Action Restore }
            'AfterKeepOff' { Invoke-BenchKitGuiBackground -Action KeepOff }
            'AfterRunAgain' { Invoke-BenchKitGuiRun -Again }
            'ShareButton' { Invoke-BenchKitGuiShare -Action Send }
            'ShareRefresh' { Invoke-BenchKitGuiShare -Action Status }
            'ShareOutboxSend' { Invoke-BenchKitGuiShare -Action Outbox }
            'ShareAskAfterRun' { Invoke-BenchKitGuiShare -Action Ask }
            'ShareReview' { Invoke-BenchKitGuiShare -Action Review }
            'ShareDismiss' { Invoke-BenchKitGuiShare -Action Dismiss }
            'ElevateButton' { Invoke-BenchKitGuiElevate }
            'ThemeLight' { Switch-BenchKitGuiTheme }
            'LogClear' { $gui.Log.Clear(); if ($gui.Controls['LogBox']) { $gui.Controls['LogBox'].Clear() } }
            'Loaded' { Invoke-BenchKitGuiRefresh -What Tools, Tweaks, Recipes, Results, Closed -Recover; Invoke-BenchKitGuiShare -Action Status }
            'Tick' { Sync-BenchKitGuiJob; Sync-BenchKitGuiTypical }
            default { Write-BenchKitGuiLog "No action is wired to '$Name'." }
        }
    }
    catch { Write-BenchKitGuiLog "ERROR: $($_.Exception.Message)" }
}

function Get-BenchKitGuiClickName {
    # Controls whose Click runs Invoke-BenchKitGuiCommand with their own name.
    [CmdletBinding()]
    [OutputType([object[]], [array])]
    param()

    @('ToolsRefresh', 'ToolsSelectRecommended', 'ToolsSelectNone', 'ToolsPreview', 'ToolsInstall',
        'TweaksRefresh', 'TweaksAll', 'TweaksPreview', 'TweaksApply', 'TweaksUndo', 'TweaksUndoAll', 'TweaksRestorePoint',
        'RunPreview', 'RunStart', 'StopButton',
        'ReportRefresh', 'ReportOpen', 'ReportSaveAs', 'ReportOpenFolder', 'ReportSaveNote', 'ReportCompare', 'TypicalRefresh',
        'BackgroundScan', 'BackgroundPreview', 'BackgroundClose', 'BackgroundKill', 'BackgroundRestore', 'AfterRestart', 'AfterKeepOff', 'AfterRunAgain',
        'ShareButton', 'ShareRefresh', 'ShareOutboxSend', 'ShareAskAfterRun', 'ShareReview', 'ShareDismiss',
        'ElevateButton', 'LogClear', 'ThemeLight')
}

function Register-BenchKitGuiEvent {
    <#
    .SYNOPSIS
    Hooks up clicks, selection changes, the job timer and window closing.
    #>
    [CmdletBinding()]
    param()

    $gui = $script:BenchKitGui
    $c = $gui.Controls
    foreach ($name in (Get-BenchKitGuiClickName)) {
        $c[$name].Add_Click({ param($control) Invoke-BenchKitGuiCommand -Name $control.Name })
    }
    foreach ($name in 'TweaksScope', 'RunRecipe', 'ReportGrid') {
        $c[$name].Add_SelectionChanged({ param($control) Invoke-BenchKitGuiCommand -Name $control.Name })
    }

    $gui.Timer = New-Object -TypeName Windows.Threading.DispatcherTimer
    $gui.Timer.Interval = [TimeSpan]::FromMilliseconds(250)
    $gui.Timer.Add_Tick({ Invoke-BenchKitGuiCommand -Name 'Tick' })

    $gui.Window.Add_Loaded({
            $script:BenchKitGui.Timer.Start()
            Invoke-BenchKitGuiCommand -Name 'Loaded'
        })
    $gui.Window.Add_Closing({
            # In a PowerShell event handler $_ is the event arguments.
            $state = $script:BenchKitGui
            if (-not $state.Job) { return }
            # Never close under a running job: a run must undo its tweaks and save first.
            $_.Cancel = $true
            if ($state.CloseWhenDone) { return }
            if (Show-BenchKitGuiConfirm -Message "'$($state.Job.Name)' is still running. Stop it and close when it has cleaned up?" -Title 'BenchKit is busy') {
                $state.CloseWhenDone = $true
                Request-BenchKitGuiJobStop
            }
        })
    $gui.Window.Add_Closed({ $script:BenchKitGui.Timer.Stop(); Stop-BenchKitGuiTypical -Confirm:$false })
}
