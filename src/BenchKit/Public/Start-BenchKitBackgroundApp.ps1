function Start-BenchKitBackgroundApp {
    <#
    .SYNOPSIS
    Brings back the background apps BenchKit closed, as the normal user (never elevated),
    with the command line they had.

    .DESCRIPTION
    Works from state/background.json, so it also covers apps closed before a crash or a
    killed BenchKit (until Windows restarts). An app that is already running again is
    just taken off the list. A saved command line can carry a one-time flag; an app that
    does not come back within a few seconds is reported as NotBack: start it yourself.

    .EXAMPLE
    Start-BenchKitBackgroundApp

    .EXAMPLE
    Start-BenchKitBackgroundApp -Id onedrive -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Low')]
    [OutputType([pscustomobject])]
    param([string[]]$Id)

    $entries = @(Read-BenchKitBackgroundStore)
    $row = { param($e, $s, $m) [pscustomobject][ordered]@{ Id = $e.id; Name = $e.name; Status = $s; Message = $m } }
    $todo = @($entries | Where-Object { -not $Id -or $Id -contains $_.id })
    if (-not $todo) {
        Write-Verbose 'Nothing to restore: BenchKit has no closed apps on its list.'
        return
    }
    $keep = New-Object -TypeName System.Collections.Generic.List[object]
    foreach ($e in @($entries | Where-Object { $todo -notcontains $_ })) { $keep.Add($e) }
    $wait = [int](Get-BenchKitBackgroundConfig).comeBackWaitSec

    foreach ($e in $todo) {
        if (Test-BenchKitAppRunning -Path $e.path) { & $row $e 'AlreadyRunning' 'It is running again already.'; continue }
        if (-not (Test-Path -LiteralPath $e.path -PathType Leaf)) { & $row $e 'Failed' "Its program file is gone: $($e.path)"; continue }
        $arguments = Get-BenchKitLaunchArgument -CommandLine $e.commandLine -Path $e.path
        if (-not $PSCmdlet.ShouldProcess($e.name, "Start as the normal user: $($e.fileName) $arguments".TrimEnd())) {
            $keep.Add($e)
            & $row $e $(if ($WhatIfPreference) { 'WhatIf' } else { 'Skipped' }) "Would start $($e.path) $arguments".TrimEnd()
            continue
        }
        try { Start-BenchKitUserProcess -FilePath $e.path -Arguments $arguments -Confirm:$false }
        catch {
            $keep.Add($e)
            & $row $e 'Failed' $_.Exception.Message
            continue
        }
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $back = $false
        do {
            $back = Test-BenchKitAppRunning -Path $e.path
            if (-not $back) { Start-Sleep -Milliseconds 500 }
        } while (-not $back -and $watch.Elapsed.TotalSeconds -lt $wait)
        if ($back) { & $row $e 'Restarted' 'Running again.' }
        else { & $row $e 'NotBack' "Started, but it is not running after $wait s (its saved command line may have had a one-time flag). Start it yourself." }
    }
    Write-BenchKitBackgroundStore -Entries $keep.ToArray() -Confirm:$false -WhatIf:$false
}
