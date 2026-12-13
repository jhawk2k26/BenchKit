function Stop-BenchKitBackgroundApp {
    <#
    .SYNOPSIS
    Closes background apps before a run, politely by default. Saves each app's path and
    command line first, so Start-BenchKitBackgroundApp can bring it back, even after a
    crash or a killed BenchKit.

    .DESCRIPTION
    Polite: the app's own exit command where data/background.json has one (such as
    OneDrive.exe /shutdown), otherwise a close message to its windows; then it waits.
    An app that stays open is reported as StillRunning. -Kill ends it outright and LOSES
    ANY UNSAVED WORK in it; it asks first unless -Force. Only apps that
    Get-BenchKitBackgroundApp lists can be closed: Windows, security software, drivers
    and BenchKit's tools are refused. Nothing is disabled, uninstalled or removed from
    startup, and no service is stopped, so apps restarted by their own service (Armoury
    Crate, iCUE, G Hub and the like) come back.

    .EXAMPLE
    Stop-BenchKitBackgroundApp -Id onedrive, steam -WhatIf

    .EXAMPLE
    Get-BenchKitBackgroundApp | Where-Object Impact -eq High | Stop-BenchKitBackgroundApp
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, ValueFromPipelineByPropertyName)]
        [ValidateNotNullOrEmpty()]
        [string[]]$Id,

        # End the processes instead of asking them to close. Unsaved work is lost.
        [switch]$Kill,

        # With -Kill: do not ask again (the GUI has already warned).
        [switch]$Force,

        [object]$Class
    )

    begin { $ids = New-Object -TypeName System.Collections.Generic.List[string] }
    process { foreach ($i in $Id) { $ids.Add($i) } }
    end {
        $cfg = Get-BenchKitBackgroundConfig
        if (-not $Class) {
            try { $Class = Get-BenchKitClass } catch { Write-Verbose "No hardware class: $($_.Exception.Message)" }
        }
        $scan = Measure-BenchKitBackground -Class $Class -NoSample -AllOther
        $row = { param($i, $n, $s, $m) [pscustomobject][ordered]@{ Id = $i; Name = $n; Status = $s; Message = $m } }
        $targets = @()
        foreach ($i in @($ids | Select-Object -Unique)) {
            $app = $scan.Apps | Where-Object { $_.Id -eq $i } | Select-Object -First 1
            if ($app) { $targets += $app }
            else { & $row $i $i 'NotListed' 'Not running, or protected: BenchKit never closes Windows, security software, drivers or its own tools.' }
        }
        if (-not $targets) { return }
        if ($Kill -and -not $Force -and -not $WhatIfPreference) {
            $names = ($targets | ForEach-Object { $_.Name }) -join ', '
            if (-not $PSCmdlet.ShouldContinue("Kill ${names}? Anything unsaved in them is lost.", 'Kill background apps')) { return }
        }

        foreach ($app in $targets) {
            $how = if ($Kill) { 'Kill (unsaved work is lost)' } elseif ($app.ExitCommand) { "Close with '$($app.FileName) $($app.ExitCommand)'" } else { 'Close its windows politely' }
            if (-not $PSCmdlet.ShouldProcess("$($app.Name) ($($app.Processes) process(es))", $how)) {
                & $row $app.Id $app.Name $(if ($WhatIfPreference) { 'WhatIf' } else { 'Skipped' }) $how
                continue
            }
            # Saved before anything is closed, so a crash right now still leaves a way back.
            $entry = [pscustomobject][ordered]@{
                id = $app.Id; name = $app.Name; fileName = $app.FileName; path = $app.Path; commandLine = $app.CommandLine
                closedAt = (Get-Date).ToUniversalTime().ToString('o'); method = $(if ($Kill) { 'kill' } else { 'polite' })
            }
            $saved = @(Read-BenchKitBackgroundStore | Where-Object { $_.path -ne $app.Path }) + $entry
            Write-BenchKitBackgroundStore -Entries $saved -Confirm:$false -WhatIf:$false

            $left = @($app.ProcessIds)
            $message = ''
            try {
                if ($Kill) {
                    foreach ($p in $left) { if (Get-Process -Id $p -ErrorAction SilentlyContinue) { Invoke-BenchKitKillTree -ProcessId $p } }
                    $left = @(Wait-BenchKitProcessExit -ProcessId $left -TimeoutSec 5)
                }
                else {
                    if ($app.ExitCommand) {
                        # As the normal user: OneDrive refuses to run elevated.
                        Start-BenchKitUserProcess -FilePath $app.Path -Arguments $app.ExitCommand -Confirm:$false
                        $left = @(Wait-BenchKitProcessExit -ProcessId $left -TimeoutSec ([int]$cfg.politeTimeoutSec))
                    }
                    if ($left) {
                        if ((Send-BenchKitCloseMessage -ProcessId $left) -eq 0) { $message = 'It has no window to ask. ' }
                        $left = @(Wait-BenchKitProcessExit -ProcessId $left -TimeoutSec ([int]$cfg.politeTimeoutSec))
                    }
                }
            }
            catch { $message = "$($_.Exception.Message) " }

            if ($left) {
                Write-BenchKitBackgroundStore -Entries @(Read-BenchKitBackgroundStore | Where-Object { $_.path -ne $app.Path }) -Confirm:$false -WhatIf:$false
                $hint = if ($Kill) { 'It could not be ended (it may run elevated: run BenchKit as administrator).' } else { 'It did not close politely. Kill it if you must; unsaved work in it is lost.' }
                & $row $app.Id $app.Name 'StillRunning' ($message + $hint)
            }
            else {
                $done = if ($Kill) { 'Killed' } else { 'Closed' }
                $note = if ($app.SelfRestarting) { ' Its own service usually starts it again.' } else { '' }
                & $row $app.Id $app.Name $done ($message + 'Start-BenchKitBackgroundApp brings it back.' + $note)
            }
        }
    }
}
