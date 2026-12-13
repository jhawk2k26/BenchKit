# Moves module output into the GUI's tables and header. Tables are System.Data.DataTable
# because WPF binds to them the same way on Windows PowerShell 5.1 and on pwsh 7.
# No WPF types here: controls are looked up by name and skipped when there is no window.

function Add-BenchKitGuiRow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Table,
        [Parameter(Mandatory)][Collections.IDictionary]$Value
    )

    $t = $script:BenchKitGui.Tables[$Table]
    $row = $t.NewRow()
    foreach ($col in $t.Columns) {
        $v = if ($Value.Contains($col.ColumnName)) { $Value[$col.ColumnName] } else { $null }
        if ($col.DataType -eq [bool]) { $row[$col.ColumnName] = [bool]$v }
        elseif ($v -is [bool]) { $row[$col.ColumnName] = $(if ($v) { 'Yes' } else { 'No' }) }
        elseif ($null -eq $v) { $row[$col.ColumnName] = '' }
        else { $row[$col.ColumnName] = [string]$v }
    }
    $t.Rows.Add($row)
}

function Get-BenchKitGuiChecked {
    # Ids of the checked rows of the Tools or Tweaks table, optionally filtered.
    [CmdletBinding()]
    [OutputType([object[]], [array])]
    param(
        [Parameter(Mandatory)][ValidateSet('Tools', 'Tweaks', 'Background')][string]$Table,
        [scriptblock]$Where
    )

    $rows = @($script:BenchKitGui.Tables[$Table].DefaultView | Where-Object { $_['Selected'] })
    if ($Where) { $rows = @($rows | Where-Object $Where) }
    @($rows | ForEach-Object { [string]$_['Id'] })
}

function Get-BenchKitGuiValue {
    # Reads a checkbox (bool), combo box (selected text) or text box by control name.
    [CmdletBinding()]
    [OutputType([bool], [string])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [AllowNull()][object]$Default
    )

    $control = $script:BenchKitGui.Controls[$Name]
    if (-not $control) { return $Default }
    $props = $control.PSObject.Properties
    if ($props['IsChecked']) { return [bool]$control.IsChecked }
    if ($props['SelectedItem']) {
        $item = $control.SelectedItem
        if ($null -eq $item) { return $Default }
        if ($item.PSObject.Properties['Content']) { return [string]$item.Content }
        return [string]$item
    }
    [string]$control.Text
}

function ConvertTo-BenchKitGuiLocalTime {
    # startedAt is an ISO string on 5.1 and already a DateTime on pwsh 7 (ConvertFrom-Json).
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Value)

    if ($null -eq $Value -or '' -eq $Value) { return '' }
    try {
        $d = if ($Value -is [datetime]) { $Value } else { [datetime]::Parse([string]$Value, [cultureinfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) }
        $d.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss')
    }
    catch { [string]$Value }
}

function Import-BenchKitGuiData {
    <#
    .SYNOPSIS
    Takes the tagged objects a refresh job returns ({ Kind; Value }) and rebuilds the
    table for every kind in -Kind (so an empty list clears its table).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Kind,
        [AllowNull()][object[]]$Item
    )

    $gui = $script:BenchKitGui
    $c = $gui.Controls
    $items = @($Item | Where-Object { $_ })
    $of = { param($k) @($items | Where-Object { $_.Kind -eq $k } | ForEach-Object { $_.Value }) }

    $class = & $of 'Class' | Select-Object -First 1
    if ($class) {
        $gui.Class = $class
        $hw = $class.Hardware
        if ($c['HardwareText']) { $c['HardwareText'].Text = '{0} | {1} | {2}' -f (Get-BenchKitValue $hw 'CpuName' 'Unknown CPU'), (Get-BenchKitValue $hw 'GpuName' 'Unknown GPU'), (Get-BenchKitValue $hw 'FormFactor' '') }
        if ($c['ClassText']) { $c['ClassText'].Text = "Hardware class: $($class.Name) ($($class.Id)). $($class.Notes)" }
    }

    if ($Kind -contains 'Tools') {
        $old = @{}
        foreach ($v in $gui.Tables.Tools.DefaultView) { $old[[string]$v['Id']] = @{ Selected = [bool]$v['Selected']; Installed = [string]$v['Installed'] } }
        $gui.Tables.Tools.Clear()
        foreach ($t in (& $of 'Tool')) {
            $installed = if ($null -eq $t.Installed) { '' } elseif ($t.Installed) { 'Yes' } else { 'No' }
            # First load: pre-check what is recommended and missing. Later: keep the user's
            # checks, but drop the check from a tool that has just been installed.
            $selected = if ($old.ContainsKey($t.Id)) { $old[$t.Id].Selected -and -not ($installed -eq 'Yes' -and $old[$t.Id].Installed -ne 'Yes') }
            else { $t.Recommended -and $installed -ne 'Yes' -and $t.Source -ne 'detect' }
            Add-BenchKitGuiRow -Table Tools -Value @{
                Selected = $selected; Id = $t.Id; Name = $t.Name; Category = $t.Category; Source = $t.Source; Installed = $installed
                Recommended = $(if ($t.Recommended) { 'Yes' } else { '' }); Automatable = $(if ($t.Automatable) { 'Yes' } else { '' }); License = $t.License
            }
        }
    }

    if ($Kind -contains 'Tweaks') {
        $old = @{}
        foreach ($v in $gui.Tables.Tweaks.DefaultView) { $old[[string]$v['Id']] = [bool]$v['Selected'] }
        $gui.Tables.Tweaks.Clear()
        foreach ($t in (& $of 'Tweak')) {
            Add-BenchKitGuiRow -Table Tweaks -Value @{
                Selected = ($old.ContainsKey($t.Id) -and $old[$t.Id]); Id = $t.Id; Name = $t.Name; Scope = $t.Scope; Status = $t.Status
                Current = $t.Current; Target = $t.Target; Pending = $(if ($t.Pending) { 'Yes' } else { '' }); Description = $t.Description
            }
        }
    }

    if ($Kind -contains 'Recipes') {
        $gui.Recipes = @(& $of 'Recipe')
        $combo = $c['RunRecipe']
        if ($combo) {
            $index = [math]::Max(0, $combo.SelectedIndex)
            $combo.Items.Clear()
            foreach ($r in $gui.Recipes) { [void]$combo.Items.Add([string]$r.Name) }
            if ($gui.Recipes.Count) { $combo.SelectedIndex = [math]::Min($index, $gui.Recipes.Count - 1) }
        }
        Show-BenchKitGuiRecipe
    }

    if ($Kind -contains 'Closed') {
        $closed = @(& $of 'Closed')
        $wasEmpty = -not @($gui.Closed).Count
        Import-BenchKitGuiBackground -Kind Closed -Item $closed
        # A crash or a killed BenchKit left apps closed: say so once, when the window opens.
        if ($closed -and $wasEmpty) { Write-BenchKitGuiLog ('BenchKit closed these apps and has not brought them back: {0}. Use Restart them (Run tab) or Restore (Background tab).' -f (($closed | ForEach-Object { $_.Name }) -join ', ')) }
    }

    if ($Kind -contains 'Results') {
        $gui.Tables.Results.Clear()
        foreach ($r in (& $of 'Result')) {
            $scores = @(Get-BenchKitValue $r 'steps' @() | Where-Object { $_ -and (Get-BenchKitValue $_ 'score' $null) } | ForEach-Object { '{0} {1} {2}' -f $_.id, $_.score.value, $_.score.unit }) -join '; '
            $sensors = Get-BenchKitValue $r 'sensors' $null
            Add-BenchKitGuiRow -Table Results -Value @{
                Path = (Get-BenchKitValue $r 'ResultPath' ''); Started = (ConvertTo-BenchKitGuiLocalTime (Get-BenchKitValue $r 'startedAt' $null))
                Recipe = (Get-BenchKitValue (Get-BenchKitValue $r 'recipe' $null) 'id' ''); Status = (Get-BenchKitValue $r 'status' '')
                Scores = $scores; PeakCpu = (Get-BenchKitValue $sensors 'peakCpuTempC' $null); PeakGpu = (Get-BenchKitValue $sensors 'peakGpuTempC' $null)
                Notes = (Get-BenchKitValue $r 'notes' '')
            }
        }
    }
}

function Get-BenchKitGuiRecipe {
    # The recipe picked on the Run tab (the first one when there is no window).
    [CmdletBinding()]
    [OutputType([object])]
    param()

    $gui = $script:BenchKitGui
    if (-not @($gui.Recipes).Count) { return $null }
    $combo = $gui.Controls['RunRecipe']
    $index = if ($combo -and $combo.SelectedIndex -ge 0) { $combo.SelectedIndex } else { 0 }
    @($gui.Recipes)[[math]::Min($index, @($gui.Recipes).Count - 1)]
}

function Show-BenchKitGuiRecipe {
    # Fills the step list and the description for the picked recipe.
    [CmdletBinding()]
    param()

    $gui = $script:BenchKitGui
    $gui.Tables.Steps.Clear()
    $recipe = Get-BenchKitGuiRecipe
    if (-not $recipe) { return }
    foreach ($s in $recipe.Steps) {
        $settings = @($s.PSObject.Properties | Where-Object { $_.Name -notin 'id', 'name', 'kind', 'tool' } | ForEach-Object { '{0}={1}' -f $_.Name, $_.Value }) -join ', '
        Add-BenchKitGuiRow -Table Steps -Value @{ Id = $s.id; Name = (Get-BenchKitValue $s 'name' $s.id); Kind = $s.kind; Tool = (Get-BenchKitValue $s 'tool' ''); Settings = $settings }
    }
    $text = $gui.Controls['RunRecipeText']
    if ($text) { $text.Text = [string]$recipe.Description + $(if ($recipe.Overridden) { ' (adjusted for your hardware class)' } else { '' }) }
}
