# GUI core: the state object, window loading, the log, dialogs and the CLI parity map.
# One GUI per process. Everything the handlers need lives in $script:BenchKitGui, so the
# code does not depend on which scope WPF happens to call an event handler from.

$script:BenchKitGui = $null

function Get-BenchKitGuiParity {
    <#
    .SYNOPSIS
    Maps every exported function to the controls that drive it. tests/Gui.Tests.ps1
    fails when an exported function is missing here or a control is missing in the XAML.
    #>
    [CmdletBinding()]
    [OutputType([Collections.Specialized.OrderedDictionary])]
    param()

    # Assigned first: on 5.1 the analyzer reads a bare [ordered] literal as type 'ordered'.
    $map = [ordered]@{
        'Get-BenchKitInfo'         = @('InfoText')
        'Get-BenchKitHardware'     = @('HardwareText')
        'Get-BenchKitClass'        = @('ClassText')
        'Get-BenchKitTool'         = @('ToolsGrid', 'ToolsRefresh')
        'Install-BenchKitTool'     = @('ToolsInstall', 'ToolsPreview', 'ToolsForce')
        'Get-BenchKitTweak'        = @('TweaksGrid', 'TweaksRefresh', 'TweaksScope', 'TweaksAll')
        'Invoke-BenchKitTweak'     = @('TweaksApply', 'TweaksPreview')
        'Undo-BenchKitTweak'       = @('TweaksUndo', 'TweaksUndoAll')
        'New-BenchKitRestorePoint' = @('TweaksRestorePoint')
        'Get-BenchKitRecipe'       = @('RunRecipe', 'RunSteps')
        'Invoke-BenchKitRun'       = @('RunStart', 'RunPreview', 'StopButton', 'RunNotes', 'RunNoTweaks', 'RunOpenReport', 'RunCloseBackground', 'AfterRunAgain')
        'Get-BenchKitResult'       = @('ReportGrid', 'ReportRefresh')
        'Export-BenchKitReport'    = @('ReportOpen', 'ReportSaveAs')
        'Set-BenchKitResultNote'   = @('ReportNotes', 'ReportSaveNote', 'ReportAppendNote')
        'Compare-BenchKitResult'   = @('ReportCompare', 'ReportTolerance', 'ReportSwap', 'CompareGrid')
        'Compare-BenchKitBaseline' = @('TypicalGrid', 'TypicalText', 'TypicalRefresh')
        'Get-BenchKitBackgroundApp' = @('BackgroundGrid', 'BackgroundScan', 'BackgroundClosedText')
        'Stop-BenchKitBackgroundApp' = @('BackgroundPreview', 'BackgroundClose', 'BackgroundKill')
        'Start-BenchKitBackgroundApp' = @('BackgroundRestore', 'AfterRestart', 'AfterKeepOff')
        'ConvertTo-BenchKitShare'  = @('ShareJson', 'ShareRefresh', 'ShareResultText', 'ShareReview')
        'Send-BenchKitResult'      = @('ShareButton', 'ShareAskAfterRun', 'SharePromptPanel', 'ShareDismiss')
        'Send-BenchKitOutbox'      = @('ShareOutboxSend', 'ShareStatusText')
    }
    $map
}

function Get-BenchKitGuiXamlPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    Join-Path -Path (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Gui') -ChildPath 'MainWindow.xaml'
}

function Initialize-BenchKitGuiState {
    <#
    .SYNOPSIS
    Creates the state object and its empty tables. No WPF needed, so the job runner
    and the table code can be tested anywhere.
    #>
    [CmdletBinding()]
    param()

    $columns = [ordered]@{
        Tools   = @('Selected', 'Id', 'Name', 'Category', 'Source', 'Installed', 'Recommended', 'Automatable', 'License')
        Tweaks  = @('Selected', 'Id', 'Name', 'Scope', 'Status', 'Current', 'Target', 'Pending', 'Description')
        Steps   = @('Id', 'Name', 'Kind', 'Tool', 'Settings')
        Results = @('Path', 'Started', 'Recipe', 'Status', 'Scores', 'PeakCpu', 'PeakGpu', 'Notes')
        Compare = @('Metric', 'Unit', 'Reference', 'Difference', 'Delta', 'DeltaPct', 'Verdict')
        Typical = @('Step', 'Value', 'Median', 'Range', 'DiffPct', 'Band', 'Verdict', 'Samples', 'Note')
        Background = @('Selected', 'Id', 'Impact', 'Name', 'Source', 'CpuPct', 'RamMB', 'DiskMBps', 'GpuPct', 'Processes', 'Note')
    }
    $tables = @{}
    foreach ($name in $columns.Keys) {
        $t = New-Object -TypeName System.Data.DataTable -ArgumentList $name
        foreach ($c in $columns[$name]) {
            $type = if ($c -eq 'Selected') { [bool] } else { [string] }
            [void]$t.Columns.Add($c, $type)
        }
        $tables[$name] = $t
    }
    $script:BenchKitGui = @{
        Window        = $null
        Controls      = @{}
        Tables        = $tables
        Log           = (New-Object -TypeName System.Collections.Generic.List[string])
        Job           = $null
        # The vs-typical lookup runs beside the job (BenchKitGuiTypical.ps1).
        Typical       = $null
        TypicalNext   = $null
        Timer         = $null
        Class         = $null
        Recipes       = @()
        Closed        = @()
        Share         = $null
        IsAdmin       = $false
        CloseWhenDone = $false
        Theme         = 'Dark'
        # Buttons that start work; disabled while a job runs.
        Actions       = @('ToolsRefresh', 'ToolsPreview', 'ToolsInstall', 'TweaksRefresh', 'TweaksPreview', 'TweaksApply', 'TweaksUndo',
            'TweaksUndoAll', 'TweaksRestorePoint', 'RunPreview', 'RunStart', 'ReportRefresh', 'ElevateButton',
            'BackgroundScan', 'BackgroundPreview', 'BackgroundClose', 'BackgroundKill', 'BackgroundRestore', 'AfterRestart', 'AfterRunAgain',
            'ShareButton', 'ShareOutboxSend')
    }
}

function Initialize-BenchKitGuiWindow {
    <#
    .SYNOPSIS
    Loads MainWindow.xaml, collects every x:Name control into the state, binds the
    tables and wires the events. Does not show the window. Needs Windows and an STA thread.
    #>
    [CmdletBinding()]
    param()

    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { throw 'The BenchKit GUI needs Windows. The commands (BenchKit.ps1 help) work without it.' }
    if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne [Threading.ApartmentState]::STA) {
        throw 'The BenchKit GUI needs a single-threaded (STA) PowerShell. Start it with BenchKit.cmd, or run powershell.exe -STA.'
    }
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml

    Initialize-BenchKitGuiState
    $gui = $script:BenchKitGui
    $xaml = [IO.File]::ReadAllText((Get-BenchKitGuiXamlPath))
    $gui.Window = [Windows.Markup.XamlReader]::Parse($xaml)
    foreach ($name in (Get-BenchKitGuiControlName -Xaml $xaml)) {
        $control = $gui.Window.FindName($name)
        if ($control) { $gui.Controls[$name] = $control }
    }
    $gui.IsAdmin = Test-BenchKitAdmin

    $c = $gui.Controls
    $c.ToolsGrid.ItemsSource = $gui.Tables.Tools.DefaultView
    $c.TweaksGrid.ItemsSource = $gui.Tables.Tweaks.DefaultView
    $c.RunSteps.ItemsSource = $gui.Tables.Steps.DefaultView
    $c.ReportGrid.ItemsSource = $gui.Tables.Results.DefaultView
    $c.CompareGrid.ItemsSource = $gui.Tables.Compare.DefaultView
    $c.TypicalGrid.ItemsSource = $gui.Tables.Typical.DefaultView
    $c.BackgroundGrid.ItemsSource = $gui.Tables.Background.DefaultView
    # Group the Background grid by impact; the scan already lists High, Medium, Low in order.
    try {
        $view = [Windows.Data.CollectionViewSource]::GetDefaultView($c.BackgroundGrid.ItemsSource)
        if ($view -and $view.CanGroup) { $view.GroupDescriptions.Add((New-Object -TypeName Windows.Data.PropertyGroupDescription -ArgumentList 'Impact')) }
    }
    catch { Write-Verbose "Background grid not grouped: $($_.Exception.Message)" }
    $c.AdminText.Text = if ($gui.IsAdmin) { 'Running as administrator' } else { 'Not elevated: no CPU temperatures, no tweaks' }
    $c.ElevateButton.Visibility = if ($gui.IsAdmin) { 'Collapsed' } else { 'Visible' }
    $c.InfoText.Text = Get-BenchKitGuiInfoText -Info (Get-BenchKitInfo)
    # Before the events are wired, so setting the check box does not save the setting again.
    $theme = (Get-BenchKitGuiSetting).Theme
    $c.ThemeLight.IsChecked = ($theme -eq 'Light')
    Set-BenchKitGuiTheme -Name $theme

    Register-BenchKitGuiEvent
}

function Get-BenchKitGuiControlName {
    # Every x:Name of a window control in the XAML text.
    [CmdletBinding()]
    [OutputType([object[]], [array])]
    param([Parameter(Mandatory)][string]$Xaml)

    # Names inside Window.Resources belong to control templates (theme styles), not the window.
    $body = [regex]::Replace($Xaml, '(?s)<Window\.Resources>.*?</Window\.Resources>', '')
    @([regex]::Matches($body, 'x:Name="([A-Za-z0-9_]+)"') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
}

function Get-BenchKitGuiInfoText {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$Info)

    $version = if ($Info.Prerelease) { "$($Info.Version)-$($Info.Prerelease)" } else { $Info.Version }
    "BenchKit $version | PowerShell $($Info.PowerShellVersion) ($($Info.PowerShellEdition)) | $($Info.Root)"
}

function Write-BenchKitGuiLog {
    # Adds a time-stamped line to the log list and, when the window exists, the log box.
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Message)

    $gui = $script:BenchKitGui
    if (-not $gui) { return }
    $line = '{0}  {1}' -f (Get-Date).ToString('HH:mm:ss'), $Message
    $gui.Log.Add($line)
    $box = $gui.Controls['LogBox']
    if ($box) {
        $box.AppendText($line + [Environment]::NewLine)
        $box.ScrollToEnd()
    }
}

function Write-BenchKitGuiRow {
    # Logs the Id/Name, Status, Message rows the module's action commands return.
    [CmdletBinding()]
    param([AllowNull()][object[]]$Row)

    foreach ($r in @($Row | Where-Object { $_ })) {
        $label = Get-BenchKitValue $r 'Name' (Get-BenchKitValue $r 'Id' '')
        $status = Get-BenchKitValue $r 'Status' ''
        $message = Get-BenchKitValue $r 'Message' (Get-BenchKitValue $r 'Description' '')
        Write-BenchKitGuiLog ('  {0}: {1}. {2}' -f $label, $status, $message)
    }
}

function Show-BenchKitGuiStatus {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    $box = $script:BenchKitGui.Controls['StatusText']
    if ($box) { $box.Text = $Text }
}

function Enable-BenchKitGuiAction {
    # Busy: action buttons off, Stop on. Idle: the reverse.
    [CmdletBinding()]
    param([Parameter(Mandatory)][bool]$Enabled)

    $c = $script:BenchKitGui.Controls
    foreach ($name in $script:BenchKitGui.Actions) { if ($c[$name]) { $c[$name].IsEnabled = $Enabled } }
    if ($c['StopButton']) { $c['StopButton'].IsEnabled = -not $Enabled }
}

function Show-BenchKitGuiConfirm {
    # Yes/No box. Kept in one place so tests can mock it.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Message,
        [string]$Title = 'BenchKit'
    )

    $answer = [Windows.MessageBox]::Show($script:BenchKitGui.Window, $Message, $Title, [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Warning, [Windows.MessageBoxResult]::No)
    $answer -eq [Windows.MessageBoxResult]::Yes
}

function Read-BenchKitGuiSavePath {
    # Save-as dialog for a report. Returns $null when cancelled.
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$FileName = 'report.html')

    $dialog = New-Object -TypeName Microsoft.Win32.SaveFileDialog
    $dialog.Filter = 'HTML report (*.html)|*.html'
    $dialog.FileName = $FileName
    if ($dialog.ShowDialog($script:BenchKitGui.Window)) { $dialog.FileName } else { $null }
}

function Invoke-BenchKitElevation {
    <#
    .SYNOPSIS
    Starts "BenchKit.ps1 gui" elevated (one UAC prompt) in Windows PowerShell with the
    same execution policy. Returns $true when the elevated window was started, $false
    when UAC was declined or failed (with a warning).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    # Always Windows PowerShell: LibreHardwareMonitor's library only loads there (see
    # Open-BenchKitSensor), and it is on every Windows PC.
    $exe = '{0}\System32\WindowsPowerShell\v1.0\powershell.exe' -f $env:SystemRoot
    $launcher = Join-Path -Path (Get-BenchKitRoot) -ChildPath 'BenchKit.ps1'
    # ShellExecute with RunAs starts from a fresh environment, so nothing (PSModulePath
    # included) leaks in from the process that asked.
    $arguments = @('-NoProfile', '-ExecutionPolicy', [string](Get-ExecutionPolicy), '-File', ('"{0}"' -f $launcher), 'gui')
    try {
        Start-Process -FilePath $exe -ArgumentList $arguments -Verb RunAs -ErrorAction Stop
        $true
    }
    catch {
        Write-Warning "Not elevated ($($_.Exception.Message)). BenchKit opens without admin rights: no tweaks, no restore point, no CPU temperatures."
        $false
    }
}

function Invoke-BenchKitGuiElevate {
    # The window's "Restart as administrator" button.
    [CmdletBinding()]
    param()

    $warnings = @()
    if (Invoke-BenchKitElevation -WarningAction SilentlyContinue -WarningVariable warnings) { $script:BenchKitGui.Window.Close() }
    else { foreach ($w in $warnings) { Write-BenchKitGuiLog "Not restarted: $w" } }
}
