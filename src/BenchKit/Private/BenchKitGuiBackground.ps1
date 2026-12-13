# The Background tab and the after-run prompt on the Run tab. Same pattern as the rest of
# the GUI: each button runs the public command it stands for in a job, previews use -WhatIf,
# and nothing here needs WPF types.

function Get-BenchKitGuiBackgroundScript {
    # The job scripts behind the Background tab's buttons.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][ValidateSet('Scan', 'Stop', 'Start')][string]$Name)

    switch ($Name) {
        'Scan' {
            @'
param($Class)
Get-BenchKitBackgroundApp -Class $Class | ForEach-Object { [pscustomobject]@{ Kind = 'App'; Value = $_ } }
Get-BenchKitBackgroundApp -Closed | ForEach-Object { [pscustomobject]@{ Kind = 'Closed'; Value = $_ } }
'@
        }
        'Stop' { 'param($Class, [string[]]$Id, [bool]$Kill, [bool]$Preview) Stop-BenchKitBackgroundApp -Id $Id -Class $Class -Kill:$Kill -Force:$Kill -WhatIf:$Preview -Confirm:$false' }
        'Start' { 'param([string[]]$Id, [bool]$Preview) if ($Id) { Start-BenchKitBackgroundApp -Id $Id -WhatIf:$Preview -Confirm:$false } else { Start-BenchKitBackgroundApp -WhatIf:$Preview -Confirm:$false }' }
    }
}

function Import-BenchKitGuiBackground {
    <#
    .SYNOPSIS
    Fills the Background grid from a scan (Kind App, keeping the user's checks; new apps
    start checked when their impact is High or Medium) and the closed-app list (Kind
    Closed), which also shows or hides the after-run prompt.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Apps', 'Closed')][string]$Kind,
        [AllowNull()][AllowEmptyCollection()][object[]]$Item
    )

    $gui = $script:BenchKitGui
    $items = @($Item | Where-Object { $_ })
    if ($Kind -eq 'Apps') {
        $old = @{}
        foreach ($v in $gui.Tables.Background.DefaultView) { $old[[string]$v['Id']] = [bool]$v['Selected'] }
        $gui.Tables.Background.Clear()
        foreach ($a in $items) {
            Add-BenchKitGuiRow -Table Background -Value @{
                Selected = $(if ($old.ContainsKey($a.Id)) { $old[$a.Id] } else { [bool]$a.Suggested })
                Id = $a.Id; Impact = $a.Impact; Name = $a.Name; Source = $a.Source; CpuPct = $a.CpuPct; RamMB = $a.RamMB
                DiskMBps = $a.DiskMBps; GpuPct = $a.GpuPct; Processes = $a.Processes; Note = $a.Note
            }
        }
        return
    }
    $gui.Closed = @($items)
    $names = @($items | ForEach-Object { [string]$_.Name })
    $c = $gui.Controls
    $text = if ($names) { 'Closed by BenchKit and not restored yet: ' + ($names -join ', ') } else { 'BenchKit has not closed any app.' }
    if ($c['BackgroundClosedText']) { $c['BackgroundClosedText'].Text = $text }
    if ($c['AfterRunText']) { $c['AfterRunText'].Text = "BenchKit closed $($names -join ', '). Bring them back, keep them off, or run again with them closed." }
    if ($c['AfterRunPanel']) { $c['AfterRunPanel'].Visibility = $(if ($names) { 'Visible' } else { 'Collapsed' }) }
}

function Invoke-BenchKitGuiBackground {
    <#
    .SYNOPSIS
    Background tab and after-run prompt actions: Scan, Preview, Close, Kill, Restore, KeepOff.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('Scan', 'Preview', 'Close', 'Kill', 'Restore', 'KeepOff')][string]$Action)

    $gui = $script:BenchKitGui
    switch ($Action) {
        'Scan' {
            [void](Invoke-BenchKitGuiJob -Name 'Scan background apps (about 5 s)' -Script (Get-BenchKitGuiBackgroundScript -Name Scan) -Arguments @{ Class = $gui.Class } -OnDone {
                    $Results = $args[0]; $Failure = $args[2]
                    if ($Failure) { return }
                    Import-BenchKitGuiBackground -Kind Apps -Item @($Results | Where-Object { $_.Kind -eq 'App' } | ForEach-Object { $_.Value })
                    Import-BenchKitGuiBackground -Kind Closed -Item @($Results | Where-Object { $_.Kind -eq 'Closed' } | ForEach-Object { $_.Value })
                    Write-BenchKitGuiLog "  $($script:BenchKitGui.Tables.Background.Rows.Count) background app(s) listed. High and Medium impact ones are checked."
                })
        }
        'KeepOff' {
            $names = @($gui.Closed | ForEach-Object { [string]$_.Name })
            if ($gui.Controls['AfterRunPanel']) { $gui.Controls['AfterRunPanel'].Visibility = 'Collapsed' }
            Write-BenchKitGuiLog "Keeping off: $($names -join ', '). They stay closed only until you press Restore on the Background tab or Windows restarts. Nothing was disabled."
        }
        'Restore' {
            [void](Invoke-BenchKitGuiJob -Name 'Restore background apps' -Script (Get-BenchKitGuiBackgroundScript -Name Start) -Arguments @{ Id = @(); Preview = $false } -OnDone {
                    param($Results)
                    if (-not $Results) { Write-BenchKitGuiLog '  Nothing to restore.' }
                    Write-BenchKitGuiRow -Row $Results
                    Invoke-BenchKitGuiRefresh -What Closed
                })
        }
        default {
            $ids = @(Get-BenchKitGuiChecked -Table Background)
            if (-not $ids) { Write-BenchKitGuiLog 'Scan, then check at least one app on the Background tab first.'; return }
            $kill = $Action -eq 'Kill'
            $preview = $Action -eq 'Preview'
            if (-not $preview) {
                $names = (@($gui.Tables.Background.DefaultView | Where-Object { $_['Selected'] } | ForEach-Object { '- ' + $_['Name'] }) -join "`n")
                $question = if ($kill) { "KILL these apps?`n`n$names`n`nAnything unsaved in them is LOST. Use Close first; Kill is for apps that ignore it." }
                else { "Close these apps politely?`n`n$names`n`nSave your work in them first. Restore brings them back; nothing is disabled." }
                if (-not (Show-BenchKitGuiConfirm -Message $question -Title $(if ($kill) { 'Kill background apps' } else { 'Close background apps' }))) { return }
            }
            $arguments = @{ Class = $gui.Class; Id = $ids; Kill = $kill; Preview = $preview }
            $name = if ($preview) { 'Preview close' } elseif ($kill) { 'Kill background apps' } else { 'Close background apps' }
            [void](Invoke-BenchKitGuiJob -Name $name -Script (Get-BenchKitGuiBackgroundScript -Name Stop) -Arguments $arguments -OnDone {
                    param($Results, $Context)
                    Write-BenchKitGuiRow -Row $Results
                    if (-not $Context.Preview) { Invoke-BenchKitGuiRefresh -What Closed }
                })
        }
    }
}
