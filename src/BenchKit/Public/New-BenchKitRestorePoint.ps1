function New-BenchKitRestorePoint {
    <#
    .SYNOPSIS
    Turns on System Protection for the system drive and creates a restore point.
    Needs an elevated session. Supports -WhatIf and -Confirm.

    .DESCRIPTION
    Uses the SystemRestore WMI class (root/default) directly, which is what
    Checkpoint-Computer wraps, so it behaves the same on PowerShell 5.1 and 7.
    Windows creates at most one restore point per 24 hours by default; when one
    already exists from the last 24 hours it is reused and reported, not faked.

    .EXAMPLE
    New-BenchKitRestorePoint -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType([pscustomobject])]
    param(
        [string]$Description = 'BenchKit: before tweaks'
    )

    $drive = "$($env:SystemDrive)\"
    if (-not $PSCmdlet.ShouldProcess($drive, 'Enable System Protection and create a restore point')) {
        return [pscustomobject]@{ Status = 'WhatIf'; Description = $Description; CreationTime = $null; SequenceNumber = $null }
    }
    if (-not (Test-BenchKitAdmin)) {
        throw 'Creating a restore point needs an elevated PowerShell. Right-click PowerShell, Run as administrator, and try again.'
    }

    # Enable is a no-op when System Protection is already on for the drive.
    $enable = Invoke-CimMethod -Namespace 'root/default' -ClassName 'SystemRestore' -MethodName 'Enable' -Arguments @{ Drive = $drive }
    if ($enable.ReturnValue -ne 0) { throw "Could not turn on System Protection for $drive (error $($enable.ReturnValue))." }

    $before = Get-BenchKitLatestRestorePoint
    if ($before -and $before.CreationTime -gt (Get-Date).AddHours(-24)) {
        return [pscustomobject]@{ Status = 'Reused'; Description = $before.Description; CreationTime = $before.CreationTime; SequenceNumber = $before.SequenceNumber }
    }

    # RestorePointType 12 = MODIFY_SETTINGS, EventType 100 = BEGIN_SYSTEM_CHANGE.
    $create = Invoke-CimMethod -Namespace 'root/default' -ClassName 'SystemRestore' -MethodName 'CreateRestorePoint' -Arguments @{
        Description      = $Description
        RestorePointType = [uint32]12
        EventType        = [uint32]100
    }
    if ($create.ReturnValue -ne 0) { throw "Windows refused to create a restore point (error $($create.ReturnValue))." }

    # The new point can take several seconds to show up in SystemRestore after the method
    # returns (seen on a real run under pwsh 7), so poll before calling it a failure.
    $after = $null
    for ($i = 0; $i -lt 30; $i++) {
        $after = Get-BenchKitLatestRestorePoint
        if ($after -and -not ($before -and $after.SequenceNumber -eq $before.SequenceNumber)) { break }
        Start-Sleep -Seconds 2
    }
    if (-not $after -or ($before -and $after.SequenceNumber -eq $before.SequenceNumber)) {
        throw 'Windows reported success but no new restore point exists. Check System Protection in sysdm.cpl before applying tweaks.'
    }
    [pscustomobject]@{ Status = 'Created'; Description = $after.Description; CreationTime = $after.CreationTime; SequenceNumber = $after.SequenceNumber }
}

function Get-BenchKitLatestRestorePoint {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $points = @(Get-CimInstance -Namespace 'root/default' -ClassName 'SystemRestore' -ErrorAction SilentlyContinue)
    if (-not $points) { return $null }
    $latest = $points | Sort-Object -Property SequenceNumber | Select-Object -Last 1
    [pscustomobject]@{
        Description    = $latest.Description
        SequenceNumber = $latest.SequenceNumber
        CreationTime   = [Management.ManagementDateTimeConverter]::ToDateTime($latest.CreationTime)
    }
}
