# Background work for the GUI. A job is a script (text) run in its own runspace with the
# BenchKit module imported, so it can only use the public commands: the same ones the
# CLI uses. The window's timer calls Sync-BenchKitGuiJob to move output into the log.
# No WPF types here, so this file is testable without a window.

function Invoke-BenchKitGuiJob {
    <#
    .SYNOPSIS
    Starts Script in a new runspace. One job at a time: returns $false (and logs) when
    one is already running. OnDone gets (results array, the Arguments, failure message or $null).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Script,
        [hashtable]$Arguments = @{},
        [scriptblock]$OnDone
    )

    $gui = $script:BenchKitGui
    if ($gui.Job) {
        Write-BenchKitGuiLog "Busy: '$($gui.Job.Name)' is still running."
        return $false
    }
    $manifest = Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'BenchKit.psd1'
    $wrapper = 'param($Manifest, $Body, $Arguments) Import-Module -Name $Manifest -ErrorAction Stop; & ([scriptblock]::Create($Body)) @Arguments'
    $ps = [powershell]::Create()
    [void]$ps.AddScript($wrapper).AddArgument($manifest).AddArgument($Script).AddArgument($Arguments)
    $in = New-Object -TypeName 'System.Management.Automation.PSDataCollection[psobject]'
    $in.Complete()
    $out = New-Object -TypeName 'System.Management.Automation.PSDataCollection[psobject]'
    $gui.Job = @{
        Name       = $Name
        PowerShell = $ps
        Output     = $out
        Results    = (New-Object -TypeName System.Collections.Generic.List[object])
        Read       = @{ Output = 0; Warning = 0; Error = 0; Verbose = 0 }
        OnDone     = $OnDone
        Arguments  = $Arguments
        Stopping   = $false
        Handle     = $null
    }
    Enable-BenchKitGuiAction -Enabled $false
    Show-BenchKitGuiStatus "Working: $Name"
    Write-BenchKitGuiLog "$Name..."
    $gui.Job.Handle = $ps.BeginInvoke($in, $out)
    $true
}

function Sync-BenchKitGuiJob {
    <#
    .SYNOPSIS
    Moves the running job's new output, warnings, errors and progress lines to the log.
    When the job has ended: cleans up, re-enables the buttons and calls OnDone.
    #>
    [CmdletBinding()]
    param()

    $gui = $script:BenchKitGui
    if (-not $gui -or -not $gui.Job) { return }
    $job = $gui.Job
    # Read the flag before draining, so nothing written just before the end is missed.
    $ended = $job.Handle.IsCompleted

    foreach ($stream in 'Warning', 'Error', 'Verbose') {
        $buffer = $job.PowerShell.Streams.$stream
        while ($job.Read[$stream] -lt $buffer.Count) {
            $text = [string]$buffer[$job.Read[$stream]]
            $job.Read[$stream]++
            # CIM cmdlets narrate every query on the verbose stream; that is noise here.
            if ($stream -eq 'Verbose' -and $text -match "^(Perform operation|Operation '.*' complete)") { continue }
            $prefix = if ($stream -eq 'Verbose') { '' } else { $stream.ToUpperInvariant() + ': ' }
            Write-BenchKitGuiLog ('  ' + $prefix + $text)
        }
    }
    while ($job.Read.Output -lt $job.Output.Count) {
        $job.Results.Add($job.Output[$job.Read.Output])
        $job.Read.Output++
    }
    if (-not $ended) { return }

    $failure = $null
    try { [void]$job.PowerShell.EndInvoke($job.Handle) }
    catch {
        $e = $_.Exception
        while ($e.InnerException) { $e = $e.InnerException }
        $failure = if ($job.Stopping) { 'Stopped.' } else { $e.Message }
    }
    if (-not $failure -and $job.Stopping) { $failure = 'Stopped.' }
    $job.PowerShell.Dispose()
    $gui.Job = $null
    Enable-BenchKitGuiAction -Enabled $true
    if ($failure) { Write-BenchKitGuiLog "$($job.Name): $failure" } else { Write-BenchKitGuiLog "$($job.Name): done." }
    Show-BenchKitGuiStatus 'Ready.'

    if ($job.OnDone) {
        try { & $job.OnDone $job.Results.ToArray() $job.Arguments $failure }
        catch { Write-BenchKitGuiLog "ERROR: $($_.Exception.Message)" }
    }
    if ($gui.CloseWhenDone -and -not $gui.Job -and $gui.Window) { $gui.Window.Close() }
}

function Request-BenchKitGuiJobStop {
    <#
    .SYNOPSIS
    Asks the running job to stop, like Ctrl+C in a console: the module's finally blocks
    still run (a run kills its tool, undoes its tweaks and saves an Aborted result).
    #>
    [CmdletBinding()]
    param()

    $job = $script:BenchKitGui.Job
    if (-not $job -or $job.Stopping) { return }
    $job.Stopping = $true
    Show-BenchKitGuiStatus "Stopping: $($job.Name)"
    Write-BenchKitGuiLog "Stopping '$($job.Name)'. Waiting for it to clean up..."
    [void]$job.PowerShell.BeginStop($null, $null)
}

function Wait-BenchKitGuiJob {
    # Blocks until the job ends (tests, and nothing else: the window uses its timer).
    [CmdletBinding()]
    param([int]$TimeoutSec = 60)

    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($script:BenchKitGui.Job -and $watch.Elapsed.TotalSeconds -lt $TimeoutSec) {
        Sync-BenchKitGuiJob
        if ($script:BenchKitGui.Job) { Start-Sleep -Milliseconds 50 }
    }
    if ($script:BenchKitGui.Job) { throw "Job '$($script:BenchKitGui.Job.Name)' did not finish in $TimeoutSec s." }
}
