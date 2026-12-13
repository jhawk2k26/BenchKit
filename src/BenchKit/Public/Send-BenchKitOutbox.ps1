function Send-BenchKitOutbox {
    <#
    .SYNOPSIS
    Retries the results you pressed Share on that could not be sent (outbox/*.json),
    oldest first. Each file holds exactly the text that is sent. Invoke-BenchKitRun
    calls it at the start of every run.

    .DESCRIPTION
    Stops at the first one the server cannot be reached for (offline: the rest would fail
    too). Sent, duplicate and rejected ones leave the outbox; so do ones older than
    share.outboxMaxAgeDays in data/config.json. -WhatIf lists the outbox and sends nothing.
    These were confirmed when Share was pressed, so this does not ask again.

    .EXAMPLE
    Send-BenchKitOutbox -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param([string]$Endpoint)

    $items = @(Get-BenchKitOutboxItem)
    if (-not $items) { return }
    $cfg = Get-BenchKitShareConfig -Endpoint $Endpoint
    if (-not $cfg.Endpoint -and -not $WhatIfPreference) {
        Write-Warning "$($items.Count) result(s) wait in the outbox, but no submit URL is set."
        return
    }
    $offline = $false
    foreach ($f in $items) {
        $row = { param($status, $message) [pscustomobject]@{ Id = $f.BaseName; Name = $f.Name; Status = $status; Message = $message } }
        if ($f.LastWriteTimeUtc -lt (Get-Date).ToUniversalTime().AddDays(-$cfg.OutboxMaxAgeDays)) {
            if ($PSCmdlet.ShouldProcess($f.FullName, "Drop: older than $($cfg.OutboxMaxAgeDays) days")) {
                Remove-Item -LiteralPath $f.FullName -Force
                & $row 'Dropped' "Older than $($cfg.OutboxMaxAgeDays) days; not sent."
            }
            continue
        }
        if ($offline) { & $row 'Queued' 'Not tried: the server could not be reached for an earlier one.'; continue }
        if (-not $PSCmdlet.ShouldProcess($cfg.Endpoint, "Send $($f.Name) from the outbox")) { & $row 'WhatIf' "Waiting since $($f.LastWriteTime)."; continue }
        try {
            Test-BenchKitShareEndpoint -Uri $cfg.Endpoint
            $json = [IO.File]::ReadAllText($f.FullName)
            Test-BenchKitShareClean -Json $json -MaxBytes $cfg.MaxBytes
        }
        catch {
            Remove-Item -LiteralPath $f.FullName -Force
            & $row 'Rejected' "Dropped from the outbox: $($_.Exception.Message)"
            continue
        }
        $outcome = Get-BenchKitShareOutcome -Response (Invoke-BenchKitSharePost -Uri $cfg.Endpoint -Json $json -TimeoutSec $cfg.TimeoutSec)
        if ($outcome.Status -eq 'Queued') {
            if ($outcome.StatusCode -eq 0) { $offline = $true }
        }
        else {
            if ($outcome.Status -in 'Sent', 'Duplicate') { Add-BenchKitShareLog -Id $f.BaseName -Status $outcome.Status -Confirm:$false }
            Remove-Item -LiteralPath $f.FullName -Force
        }
        & $row $outcome.Status $outcome.Message
    }
}
