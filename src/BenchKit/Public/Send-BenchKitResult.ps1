function Send-BenchKitResult {
    <#
    .SYNOPSIS
    Shares one result: shows the exact sanitized JSON, asks, then POSTs it to the submit
    endpoint. When the server cannot be reached it is kept in the outbox and retried on
    the next run.

    .DESCRIPTION
    Nothing is sent without a yes: the confirmation shows the whole JSON (the same text
    ConvertTo-BenchKitShare prints). -Confirm:$false is for callers that already showed it
    (the GUI's Share tab). The endpoint is data/config.json share.submitUrl, or
    BENCHKIT_SHARE_URL, or -Endpoint (https, or http to localhost for a mock).
    A result already shared is skipped unless -Force (the server drops repeats anyway).

    Status per result: Sent, Duplicate (the server had it), Queued (kept in the outbox),
    Rejected (refused; not kept), Skipped or WhatIf.

    .EXAMPLE
    Get-BenchKitResult -Last 1 | Send-BenchKitResult

    .EXAMPLE
    Send-BenchKitResult -Path .\results\20261213-061109.json -Endpoint http://127.0.0.1:8787/submit
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('FullName', 'ResultPath')]
        [object]$Path,

        [string]$Endpoint,

        # Send even if this result was shared before.
        [switch]$Force
    )

    begin {
        $cfg = Get-BenchKitShareConfig -Endpoint $Endpoint
        Test-BenchKitShareEndpoint -Uri $cfg.Endpoint
    }
    process {
        $result = Resolve-BenchKitResult -InputObject $Path
        $name = [IO.Path]::GetFileName([string](Get-BenchKitValue $result 'ResultPath' ''))
        $label = if ($name) { $name } else { 'result' }
        $row = { param($id, $status, $message) [pscustomobject]@{ Id = $id; Name = $label; Status = $status; Message = $message } }
        if ((Get-BenchKitValue $result 'status' '') -eq 'Aborted') { return (& $row '' 'Skipped' 'Aborted runs are not shared: they say nothing about what is normal.') }
        $json = ConvertTo-BenchKitShareJson -Result $result -MaxBytes $cfg.MaxBytes
        $id = Get-BenchKitShareId -Result $result
        $before = @((Read-BenchKitShareState).sent | Where-Object { $_.submissionId -eq $id })
        if ($before -and -not $Force) { return (& $row $id 'Skipped' "Already shared on $($before[-1].sentAt). Use -Force to send it again.") }
        if (Test-Path -LiteralPath (Join-Path -Path (Get-BenchKitOutboxPath) -ChildPath "$id.json")) {
            if (-not $Force) { return (& $row $id 'Skipped' 'Already waiting in the outbox; Send-BenchKitOutbox sends it.') }
        }
        if (-not $PSCmdlet.ShouldProcess("$($cfg.Endpoint)`n`n$json`n", "Share this exact JSON ($label). Accepted results become part of a public dataset")) {
            if ($WhatIfPreference) { return (& $row $id 'WhatIf' "Would send $([Text.Encoding]::UTF8.GetByteCount($json)) bytes to $($cfg.Endpoint).") }
            return (& $row $id 'Skipped' 'Not sent: you said no.')
        }
        $outcome = Get-BenchKitShareOutcome -Response (Invoke-BenchKitSharePost -Uri $cfg.Endpoint -Json $json -TimeoutSec $cfg.TimeoutSec)
        switch ($outcome.Status) {
            { $_ -in 'Sent', 'Duplicate' } { Add-BenchKitShareLog -Id $id -ResultName $name -Status $outcome.Status -Confirm:$false }
            'Queued' { $null = Save-BenchKitOutbox -Id $id -Json $json -Confirm:$false }
        }
        & $row $id $outcome.Status $outcome.Message
    }
}
