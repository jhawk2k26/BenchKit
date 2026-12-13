# GUI theme: dark by default, light on request, remembered in <root>/state/gui.json
# (gitignored, next to the tweak undo store). The XAML holds the dark brushes as
# resources; switching replaces those resources and every control that uses them via
# DynamicResource repaints.

function Get-BenchKitGuiPalette {
    <#
    .SYNOPSIS
    The brush colours for a theme. Both palettes must name the same keys as the XAML.
    #>
    [CmdletBinding()]
    [OutputType([Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][ValidateSet('Dark', 'Light')][string]$Name)

    $palette = if ($Name -eq 'Dark') {
        [ordered]@{
            BkBg = '#1E1F22'; BkPanel = '#2B2D31'; BkControl = '#3A3D43'; BkHover = '#4A4E55'; BkPressed = '#5A5F68'
            BkInput = '#232428'; BkBorder = '#4A4D52'; BkFg = '#E6E6E6'; BkMuted = '#9DA1A8'; BkAccent = '#4C9AFF'
            BkSelect = '#2F4F7A'; BkAltRow = '#26282C'; BkGrid = '#3A3D43'
        }
    }
    else {
        [ordered]@{
            BkBg = '#F3F3F3'; BkPanel = '#FFFFFF'; BkControl = '#E7E7E9'; BkHover = '#D8DADF'; BkPressed = '#C8CBD2'
            BkInput = '#FFFFFF'; BkBorder = '#BFC3C8'; BkFg = '#1B1B1B'; BkMuted = '#5F646B'; BkAccent = '#0B63CE'
            BkSelect = '#CCE0FA'; BkAltRow = '#F7F8FA'; BkGrid = '#E3E5E8'
        }
    }
    $palette
}

function Get-BenchKitGuiSettingPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    Join-Path -Path (Join-Path -Path (Get-BenchKitRoot) -ChildPath 'state') -ChildPath 'gui.json'
}

function Get-BenchKitGuiSetting {
    <#
    .SYNOPSIS
    The saved GUI settings. A missing or unreadable file means the defaults (dark).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $theme = 'Dark'
    $path = Get-BenchKitGuiSettingPath
    if (Test-Path -LiteralPath $path) {
        try {
            $saved = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if ([string]$saved.theme -eq 'Light') { $theme = 'Light' }
        }
        catch { Write-Verbose "Ignoring unreadable GUI settings in ${path}: $($_.Exception.Message)" }
    }
    [pscustomobject]@{ Theme = $theme }
}

function Save-BenchKitGuiSetting {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][ValidateSet('Dark', 'Light')][string]$Theme)

    $path = Get-BenchKitGuiSettingPath
    if (-not $PSCmdlet.ShouldProcess($path, "Save GUI theme '$Theme'")) { return }
    $dir = Split-Path -Path $path -Parent
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    [pscustomobject]@{ theme = $Theme } | ConvertTo-Json | Set-Content -LiteralPath $path -Encoding UTF8
}

function Set-BenchKitGuiTheme {
    <#
    .SYNOPSIS
    Repaints the window in a theme. Without a window (tests) it only records the choice.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][ValidateSet('Dark', 'Light')][string]$Name)

    $gui = $script:BenchKitGui
    if (-not $gui) { return }
    if (-not $PSCmdlet.ShouldProcess('BenchKit window', "Use the $Name theme")) { return }
    $gui.Theme = $Name
    if (-not $gui.Window) { return }
    $palette = Get-BenchKitGuiPalette -Name $Name
    $converter = New-Object -TypeName Windows.Media.BrushConverter
    foreach ($key in $palette.Keys) {
        # BrushConverter gives a SolidColorBrush. (New-Object SolidColorBrush with a Color
        # argument stored the Color itself, which WPF refuses as a Background.)
        [Windows.Media.Brush]$brush = $converter.ConvertFromString($palette[$key])
        $brush.Freeze()
        $gui.Window.Resources.Remove($key)
        $gui.Window.Resources.Add($key, $brush)
    }
    Set-BenchKitGuiTitleBar -Dark ($Name -eq 'Dark')
}

function Switch-BenchKitGuiTheme {
    <#
    .SYNOPSIS
    The "Light mode" check box: applies its state, or flips the theme when there is no
    check box (tests), and remembers the choice.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $gui = $script:BenchKitGui
    $box = $gui.Controls['ThemeLight']
    $name = if ($box) { if ($box.IsChecked) { 'Light' } else { 'Dark' } }
    elseif ($gui.Theme -eq 'Light') { 'Dark' } else { 'Light' }
    if (-not $PSCmdlet.ShouldProcess('BenchKit window', "Switch to the $name theme")) { return }
    Set-BenchKitGuiTheme -Name $name
    try { Save-BenchKitGuiSetting -Theme $name }
    catch { Write-BenchKitGuiLog "Theme not remembered: $($_.Exception.Message)" }
}

function Set-BenchKitGuiTitleBar {
    <#
    .SYNOPSIS
    Asks Windows to draw the title bar dark or light (DWMWA_USE_IMMERSIVE_DARK_MODE, 20 on
    Windows 10 20H1+ and 11). Cosmetic only: older Windows ignores it, and failures are logged.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][bool]$Dark)

    $window = $script:BenchKitGui.Window
    if (-not $window) { return }
    if (-not $PSCmdlet.ShouldProcess('BenchKit title bar', "Dark = $Dark")) { return }
    try {
        if (-not ('BenchKit.Dwm' -as [type])) {
            Add-Type -Namespace BenchKit -Name Dwm -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("dwmapi.dll")]
public static extern int DwmSetWindowAttribute(System.IntPtr hwnd, int attribute, ref int value, int size);
'@
        }
        $handle = (New-Object -TypeName Windows.Interop.WindowInteropHelper -ArgumentList $window).EnsureHandle()
        $value = [int]$Dark
        [void][BenchKit.Dwm]::DwmSetWindowAttribute($handle, 20, [ref]$value, 4)
    }
    catch { Write-BenchKitGuiLog "Title bar colour not changed: $($_.Exception.Message)" }
}
