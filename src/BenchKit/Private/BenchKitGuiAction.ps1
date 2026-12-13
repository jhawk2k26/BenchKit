# What the GUI's buttons do. Long work goes through Invoke-BenchKitGuiJob as a script
# that calls the public commands; -WhatIf previews use the very same commands. Quick
# file work (reports, notes, compare) runs directly. Nothing here needs WPF types.

function Get-BenchKitGuiScript {
    # The job scripts. Each is the CLI command the button stands for.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][ValidateSet('Refresh', 'Install', 'Tweak', 'Undo', 'RestorePoint', 'Run')][string]$Name)

    switch ($Name) {
        'Refresh' {
            @'
param($Class, [string[]]$What, [bool]$AllTweaks, [string]$Scope, [bool]$Recover)
# A run that died (crash, power loss, closed console): save its result, undo its run tweaks.
if ($Recover) { & (Get-Module BenchKit) { Resolve-BenchKitInterruptedRun } | ForEach-Object { Write-Warning $_ } }
if (-not $Class) {
    $Class = Get-BenchKitClass
    [pscustomobject]@{ Kind = 'Class'; Value = $Class }
}
if ($What -contains 'Tools') { Get-BenchKitTool | ForEach-Object { [pscustomobject]@{ Kind = 'Tool'; Value = $_ } } }
if ($What -contains 'Tweaks') {
    $tweaks = if ($AllTweaks) { Get-BenchKitTweak -All -Scope $Scope } else { Get-BenchKitTweak -Class $Class -Scope $Scope }
    $tweaks | ForEach-Object { [pscustomobject]@{ Kind = 'Tweak'; Value = $_ } }
}
if ($What -contains 'Recipes') { Get-BenchKitRecipe -Class $Class | ForEach-Object { [pscustomobject]@{ Kind = 'Recipe'; Value = $_ } } }
if ($What -contains 'Results') { Get-BenchKitResult | ForEach-Object { [pscustomobject]@{ Kind = 'Result'; Value = $_ } } }
if ($What -contains 'Closed') { Get-BenchKitBackgroundApp -Closed | ForEach-Object { [pscustomobject]@{ Kind = 'Closed'; Value = $_ } } }
'@
        }
        'Install' { 'param([string[]]$Id, [bool]$Force, [bool]$Preview) Install-BenchKitTool -Id $Id -Force:$Force -WhatIf:$Preview -Confirm:$false' }
        'Tweak' { 'param([string[]]$Id, [bool]$Preview) Invoke-BenchKitTweak -Id $Id -WhatIf:$Preview -Confirm:$false' }
        'Undo' { 'param([string[]]$Id) if ($Id) { Undo-BenchKitTweak -Id $Id -Confirm:$false } else { Undo-BenchKitTweak -Confirm:$false }' }
        'RestorePoint' { 'New-BenchKitRestorePoint -Confirm:$false' }
        'Run' {
            # AfterRun Later, Share Never: the window asks about closed apps and sharing itself, on the Run tab.
            @'
param($Class, [string]$Recipe, [string]$Notes, [bool]$NoTweaks, [bool]$OpenReport, [bool]$Preview, [string[]]$BackgroundId)
$close = @{}
if ($BackgroundId) { $close.BackgroundId = $BackgroundId }
Invoke-BenchKitRun -Recipe $Recipe -Class $Class -Notes $Notes -NoTweaks:$NoTweaks -OpenReport:$OpenReport -AfterRun Later -Share Never -WhatIf:$Preview -Confirm:$false -Verbose @close
'@
        }
    }
}

function Invoke-BenchKitGuiRefresh {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Tools', 'Tweaks', 'Recipes', 'Results', 'Closed')][string[]]$What,
        [switch]$Recover
    )

    $arguments = @{
        Class     = $script:BenchKitGui.Class
        What      = $What
        AllTweaks = [bool](Get-BenchKitGuiValue -Name 'TweaksAll' -Default $false)
        Scope     = [string](Get-BenchKitGuiValue -Name 'TweaksScope' -Default 'All')
        Recover   = [bool]$Recover
    }
    [void](Invoke-BenchKitGuiJob -Name "Refresh $($What -join ', ')" -Script (Get-BenchKitGuiScript -Name Refresh) -Arguments $arguments -OnDone {
            param($Results, $Context, $Failure)
            if (-not $Failure) { Import-BenchKitGuiData -Kind $Context.What -Item $Results }
        })
}

function Invoke-BenchKitGuiInstall {
    [CmdletBinding()]
    param([switch]$Preview)

    $ids = @(Get-BenchKitGuiChecked -Table Tools)
    if (-not $ids) { Write-BenchKitGuiLog 'Check at least one tool first.'; return }
    if (-not $Preview) {
        $question = "Install $($ids.Count) tool(s) from winget or the publisher's site?`n`n$($ids -join ', ')`n`nEach tool comes under its own license. Several are free for personal use only."
        if (-not (Show-BenchKitGuiConfirm -Message $question -Title 'Install tools')) { return }
    }
    $arguments = @{ Id = $ids; Force = [bool](Get-BenchKitGuiValue -Name 'ToolsForce' -Default $false); Preview = [bool]$Preview }
    $name = if ($Preview) { 'Preview install' } else { 'Install tools' }
    [void](Invoke-BenchKitGuiJob -Name $name -Script (Get-BenchKitGuiScript -Name Install) -Arguments $arguments -OnDone {
            param($Results, $Context)
            Write-BenchKitGuiRow -Row $Results
            if (-not $Context.Preview) { Invoke-BenchKitGuiRefresh -What Tools }
        })
}

function Invoke-BenchKitGuiTweak {
    [CmdletBinding()]
    param([switch]$Preview)

    $ids = @(Get-BenchKitGuiChecked -Table Tweaks)
    if (-not $ids) { Write-BenchKitGuiLog 'Check at least one tweak first.'; return }
    if (-not $Preview) {
        $todo = @($script:BenchKitGui.Tables.Tweaks.DefaultView | Where-Object { $_['Selected'] -and $_['Status'] -eq 'NotApplied' })
        if (-not $todo) { Write-BenchKitGuiLog 'Nothing to apply: the checked tweaks are already set, or not available on this PC.'; return }
        if (-not $script:BenchKitGui.IsAdmin) { Write-BenchKitGuiLog 'Applying tweaks needs administrator rights (for the restore point). Use "Restart as administrator".'; return }
        $lines = ($todo | ForEach-Object { '- {0}: {1} -> {2}' -f $_['Name'], $_['Current'], $_['Target'] }) -join "`n"
        $question = "A restore point is created first, then these $($todo.Count) tweak(s) are applied:`n`n$lines`n`nYou can undo them on this tab. Continue?"
        if (-not (Show-BenchKitGuiConfirm -Message $question -Title 'Apply tweaks')) { return }
    }
    $name = if ($Preview) { 'Preview tweaks' } else { 'Apply tweaks' }
    [void](Invoke-BenchKitGuiJob -Name $name -Script (Get-BenchKitGuiScript -Name Tweak) -Arguments @{ Id = $ids; Preview = [bool]$Preview } -OnDone {
            param($Results, $Context)
            Write-BenchKitGuiRow -Row $Results
            if (-not $Context.Preview) { Invoke-BenchKitGuiRefresh -What Tweaks }
        })
}

function Invoke-BenchKitGuiUndo {
    [CmdletBinding()]
    param([switch]$All)

    $ids = @()
    if (-not $All) {
        $ids = @(Get-BenchKitGuiChecked -Table Tweaks -Where { $_['Pending'] -eq 'Yes' })
        if (-not $ids) { Write-BenchKitGuiLog 'Nothing to undo: none of the checked tweaks has a saved undo state.'; return }
    }
    $what = if ($All) { 'every tweak BenchKit has applied' } else { $ids -join ', ' }
    if (-not (Show-BenchKitGuiConfirm -Message "Put back the saved settings for $what`?" -Title 'Undo tweaks')) { return }
    [void](Invoke-BenchKitGuiJob -Name 'Undo tweaks' -Script (Get-BenchKitGuiScript -Name Undo) -Arguments @{ Id = $ids } -OnDone {
            param($Results)
            if (-not $Results) { Write-BenchKitGuiLog '  Nothing was stored to undo.' }
            Write-BenchKitGuiRow -Row $Results
            Invoke-BenchKitGuiRefresh -What Tweaks
        })
}

function Invoke-BenchKitGuiRestorePoint {
    [CmdletBinding()]
    param()

    if (-not $script:BenchKitGui.IsAdmin) { Write-BenchKitGuiLog 'Creating a restore point needs administrator rights. Use "Restart as administrator".'; return }
    [void](Invoke-BenchKitGuiJob -Name 'Create restore point' -Script (Get-BenchKitGuiScript -Name RestorePoint) -OnDone {
            param($Results)
            foreach ($r in @($Results)) { Write-BenchKitGuiLog ('  Restore point {0}: {1} ({2})' -f $r.Status, $r.Description, $r.CreationTime) }
        })
}

function Invoke-BenchKitGuiRun {
    [CmdletBinding()]
    # -Again: the after-run prompt's "Run again": same recipe, closed apps stay closed, no question.
    param([switch]$Preview, [switch]$Again)

    $gui = $script:BenchKitGui
    $recipe = Get-BenchKitGuiRecipe
    if (-not $recipe) { Write-BenchKitGuiLog 'Recipes are not loaded yet.'; return }
    $closeIds = @()
    if (-not $Again -and (Get-BenchKitGuiValue -Name 'RunCloseBackground' -Default $false)) {
        $closeIds = @(Get-BenchKitGuiChecked -Table Background)
        if (-not $closeIds) { Write-BenchKitGuiLog 'No background app is checked (scan on the Background tab first); the run closes none.' }
    }
    if (-not $Preview -and -not $Again) {
        $question = "Start '$($recipe.Name)'? $($recipe.Description)`n`nStress tests can crash an unstable PC, overheat it, or lose unsaved work. Save your work first."
        if ($closeIds) { $question += "`n`nThese background apps are closed politely first: $($closeIds -join ', '). Save your work in them." }
        if (-not $gui.IsAdmin) { $question += "`n`nNot elevated: the run will have no CPU temperatures and will skip its run tweaks." }
        if (-not (Show-BenchKitGuiConfirm -Message $question -Title 'Start run')) { return }
    }
    if ($Again -and $gui.Controls['AfterRunPanel']) { $gui.Controls['AfterRunPanel'].Visibility = 'Collapsed' }
    $arguments = @{
        Class        = $gui.Class
        Recipe       = [string]$recipe.Id
        Notes        = [string](Get-BenchKitGuiValue -Name 'RunNotes' -Default '')
        NoTweaks     = [bool](Get-BenchKitGuiValue -Name 'RunNoTweaks' -Default $false)
        OpenReport   = [bool](Get-BenchKitGuiValue -Name 'RunOpenReport' -Default $false)
        Preview      = [bool]$Preview
        BackgroundId = $closeIds
    }
    $name = if ($Preview) { "Preview run $($recipe.Id)" } else { "Run $($recipe.Id)" }
    [void](Invoke-BenchKitGuiJob -Name $name -Script (Get-BenchKitGuiScript -Name Run) -Arguments $arguments -OnDone {
            param($Results, $Context, $Failure)
            if ($Context.Preview) { Write-BenchKitGuiRow -Row $Results; return }
            $result = @($Results | Where-Object { $_ -and $_.PSObject.Properties['ResultPath'] }) | Select-Object -Last 1
            $status = if ($result) { [string]$result.status } elseif ($Failure) { 'Stopped or failed; see the Report tab' } else { 'Unknown' }
            if ($result) {
                foreach ($reason in @($result.reasons)) { Write-BenchKitGuiLog "  $reason" }
                Write-BenchKitGuiLog "  Report: $($result.ReportPath)"
            }
            $label = $script:BenchKitGui.Controls['RunStatus']
            if ($label) { $label.Text = "Last run: $status" }
            Write-BenchKitGuiLog "  Run status: $status"
            # Closed apps show the Restart / Keep off / Run again prompt on the Run tab, and a
            # finished run the share offer.
            Invoke-BenchKitGuiRefresh -What Results, Closed
            if ($result -and [string]$result.status -ne 'Aborted') { Invoke-BenchKitGuiShare -Action Offer -Path $result.ResultPath }
        })
}

function Get-BenchKitGuiSelectedResult {
    # Paths of the rows selected on the Report tab, oldest first.
    [CmdletBinding()]
    [OutputType([object[]], [array])]
    param()

    $grid = $script:BenchKitGui.Controls['ReportGrid']
    if (-not $grid) { return @() }
    @($grid.SelectedItems | ForEach-Object { [string]$_['Path'] } | Where-Object { $_ } | Sort-Object)
}

function Invoke-BenchKitGuiReport {
    <#
    .SYNOPSIS
    Report tab work on saved results: Open, SaveAs, Note, Compare, Folder.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Open', 'SaveAs', 'Note', 'Compare', 'Folder', 'Select')][string]$Action,
        [string[]]$Path = @(Get-BenchKitGuiSelectedResult)
    )

    $gui = $script:BenchKitGui
    if ($Action -eq 'Folder') {
        $dir = Get-BenchKitResultsPath
        if (Test-Path -LiteralPath $dir) { Invoke-Item -LiteralPath $dir } else { Write-BenchKitGuiLog 'No results yet: the results folder appears after the first run.' }
        return
    }
    if ($Action -eq 'Select') {
        $box = $gui.Controls['ReportNotes']
        if ($box -and $Path) { $box.Text = [string](Get-BenchKitValue (Get-BenchKitResult -Path $Path[-1]) 'notes' '') }
        return
    }
    $needed = if ($Action -eq 'Compare') { 2 } else { 1 }
    if (@($Path).Count -ne $needed) { Write-BenchKitGuiLog "Select $needed run(s) on the Report tab first ($(@($Path).Count) selected)."; return }
    switch ($Action) {
        'Open' { Write-BenchKitGuiLog "Report: $(Export-BenchKitReport -Path $Path[0] -Open)" }
        'SaveAs' {
            $target = Read-BenchKitGuiSavePath -FileName ([IO.Path]::GetFileNameWithoutExtension($Path[0]) + '.html')
            if ($target) { Write-BenchKitGuiLog "Report saved: $(Export-BenchKitReport -Path $Path[0] -OutFile $target)" }
        }
        'Note' {
            $notes = [string](Get-BenchKitGuiValue -Name 'ReportNotes' -Default '')
            $append = [bool](Get-BenchKitGuiValue -Name 'ReportAppendNote' -Default $false)
            $null = Set-BenchKitResultNote -Path $Path[0] -Notes $notes -Append:$append -Confirm:$false
            Write-BenchKitGuiLog "Notes saved and report rewritten: $($Path[0])"
            Import-BenchKitGuiData -Kind Results -Item @(Get-BenchKitResult | ForEach-Object { [pscustomobject]@{ Kind = 'Result'; Value = $_ } })
        }
        'Compare' {
            $tolerance = 0.0
            $text = [string](Get-BenchKitGuiValue -Name 'ReportTolerance' -Default '2')
            $ok = [double]::TryParse($text, [Globalization.NumberStyles]::Float, [cultureinfo]::InvariantCulture, [ref]$tolerance)
            if (-not $ok -or $tolerance -lt 0 -or $tolerance -gt 100) { Write-BenchKitGuiLog "Noise tolerance must be a number from 0 to 100, not '$text'."; return }
            # Result files are named by start time, so sorted paths are oldest first.
            $pair = @($Path | Sort-Object)
            if (Get-BenchKitGuiValue -Name 'ReportSwap' -Default $false) { [array]::Reverse($pair) }
            $warnings = @()
            $rows = @(Compare-BenchKitResult -Reference $pair[0] -Difference $pair[1] -Tolerance $tolerance -WarningAction SilentlyContinue -WarningVariable warnings)
            foreach ($w in $warnings) { Write-BenchKitGuiLog "  WARNING: $w" }
            $gui.Tables.Compare.Clear()
            foreach ($r in $rows) { Add-BenchKitGuiRow -Table Compare -Value @{ Metric = $r.Metric; Unit = $r.Unit; Reference = $r.Reference; Difference = $r.Difference; Delta = $r.Delta; DeltaPct = $r.DeltaPct; Verdict = $r.Verdict } }
            Write-BenchKitGuiLog "Compared $([IO.Path]::GetFileName($pair[0])) (reference) with $([IO.Path]::GetFileName($pair[1]))."
        }
    }
}
