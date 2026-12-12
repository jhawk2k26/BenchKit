function Show-BenchKitGui {
    <#
    .SYNOPSIS
    Opens the BenchKit window: Tools, Tweaks, Run, Report and Share tabs over the same
    commands the CLI uses. Returns when the window is closed.

    .DESCRIPTION
    Windows only. Needs a single-threaded (STA) PowerShell, which is the default for
    powershell.exe and for pwsh.exe consoles. Work runs in the background, so the
    window stays responsive and Stop works like Ctrl+C. Tweaks and CPU temperatures
    need an elevated session; the window offers to restart itself as administrator.
    The Share tab is a placeholder until the share client exists; nothing is uploaded.

    .EXAMPLE
    Show-BenchKitGui

    .EXAMPLE
    .\BenchKit.ps1
    #>
    [CmdletBinding()]
    param()

    Initialize-BenchKitGuiWindow
    try { [void]$script:BenchKitGui.Window.ShowDialog() }
    finally {
        $gui = $script:BenchKitGui
        if ($gui.Timer) { $gui.Timer.Stop() }
        $gui.CloseWhenDone = $false
        if ($gui.Job) {
            # Only reachable if the window died under a job: stop it and let it clean up.
            Request-BenchKitGuiJobStop
            try { Wait-BenchKitGuiJob -TimeoutSec 120 } catch { Write-Warning $_.Exception.Message }
        }
        $script:BenchKitGui = $null
    }
}
