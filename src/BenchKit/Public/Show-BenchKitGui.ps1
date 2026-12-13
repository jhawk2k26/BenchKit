function Show-BenchKitGui {
    <#
    .SYNOPSIS
    Opens the BenchKit window: Tools, Tweaks, Run, Report and Share tabs over the same
    commands the CLI uses. Returns when the window is closed.

    .DESCRIPTION
    Windows only. Needs a single-threaded (STA) PowerShell, which is the default for
    powershell.exe and for pwsh.exe consoles. Work runs in the background, so the
    window stays responsive and Stop works like Ctrl+C. Tweaks and CPU temperatures
    need an elevated session, so when not elevated it asks for admin once (UAC) and
    opens the window elevated. Declining, or -NoElevate, opens it without admin rights.
    The Share tab shows the exact JSON Share would send for the run picked on the Report
    tab; nothing is uploaded until you press Share and say yes.

    .EXAMPLE
    Show-BenchKitGui

    .EXAMPLE
    Show-BenchKitGui -NoElevate

    .EXAMPLE
    .\BenchKit.ps1
    #>
    [CmdletBinding()]
    param(
        # Open without asking for admin rights (no tweaks, no restore point, no CPU temperatures).
        [switch]$NoElevate
    )

    # Tweaks, the restore point and LHM's temperature driver all need admin, so ask once
    # up front (one UAC prompt) instead of per task. If the elevated window starts, this
    # one is not needed. Declined: carry on unelevated.
    $onWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
    if (-not $NoElevate -and $onWindows -and -not (Test-BenchKitAdmin)) {
        if (Invoke-BenchKitElevation) { return }
    }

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
