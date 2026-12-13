# Sending: the HTTP call, the outbox (<root>/outbox, gitignored) and the share log and
# setting (<root>/state/share.json). Server contract (docs/share.md): 2xx accepted,
# 409 already have it, 429 / 5xx / 408 / no answer try later, other 4xx rejected.

function Get-BenchKitOutboxPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    Join-Path -Path (Get-BenchKitRoot) -ChildPath 'outbox'
}

function Get-BenchKitShareStatePath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    Join-Path -Path (Join-Path -Path (Get-BenchKitRoot) -ChildPath 'state') -ChildPath 'share.json'
}

function Read-BenchKitShareState {
    # { askAfterRun, sent = [ { submissionId, result, sentAt, status } ] }
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $path = Get-BenchKitShareStatePath
    $data = $null
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        try { $data = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json }
        catch { Write-Warning "Ignoring a damaged $path ($($_.Exception.Message))." }
    }
    [pscustomobject]@{
        askAfterRun = [bool](Get-BenchKitValue $data 'askAfterRun' $true)
        sent        = @(Get-BenchKitValue $data 'sent' @() | Where-Object { $_ })
    }
}

function Write-BenchKitShareState {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][object]$State)

    $path = Get-BenchKitShareStatePath
    if (-not $PSCmdlet.ShouldProcess($path, 'Save the share log and setting')) { return }
    $dir = Split-Path -Path $path -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $json = [pscustomobject][ordered]@{ schemaVersion = 1; askAfterRun = [bool]$State.askAfterRun; sent = @($State.sent) } | ConvertTo-Json -Depth 5
    [IO.File]::WriteAllText($path, $json, (New-Object -TypeName Text.UTF8Encoding -ArgumentList $false))
}

function Add-BenchKitShareLog {
    # Records a submission that the server took (Sent or Duplicate).
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Id, [AllowEmptyString()][string]$ResultName = '', [Parameter(Mandatory)][string]$Status)

    $state = Read-BenchKitShareState
    $entry = [pscustomobject][ordered]@{ submissionId = $Id; result = $ResultName; sentAt = (Get-Date).ToUniversalTime().ToString('o'); status = $Status }
    $state.sent = @($state.sent | Where-Object { $_.submissionId -ne $Id }) + $entry
    Write-BenchKitShareState -State $state -WhatIf:$WhatIfPreference -Confirm:$false
}

function Set-BenchKitShareAsk {
    # The "ask me after each run" setting (CLI "Never ask again", GUI check box).
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][bool]$Ask)

    $state = Read-BenchKitShareState
    $state.askAfterRun = $Ask
    Write-BenchKitShareState -State $state -WhatIf:$WhatIfPreference -Confirm:$false
}

function Invoke-BenchKitSharePost {
    <#
    .SYNOPSIS
    POSTs the JSON. Never throws: returns StatusCode (0 when there was no answer),
    Body and Error. Kept apart so tests can mock it.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Uri, [Parameter(Mandatory)][string]$Json, [int]$TimeoutSec = 20)

    # Windows PowerShell 5.1 may not offer TLS 1.2 by default; add it, take nothing away.
    if ($PSVersionTable.PSEdition -eq 'Desktop') { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 }
    $request = @{
        Uri = $Uri; Method = 'Post'; Body = [Text.Encoding]::UTF8.GetBytes($Json); ContentType = 'application/json; charset=utf-8'
        UserAgent = "BenchKit/$((Get-BenchKitInfo).Version)"; TimeoutSec = $TimeoutSec; MaximumRedirection = 0
        # Without it, 5.1 asks before parsing a page with Internet Explorer's engine (KB5074596).
        UseBasicParsing = $true; ErrorAction = 'Stop'
    }
    try {
        $r = Invoke-WebRequest @request
        return [pscustomobject]@{ StatusCode = [int]$r.StatusCode; Body = [string]$r.Content; Error = $null }
    }
    catch {
        $response = $null
        if ($_.Exception.PSObject.Properties['Response']) { $response = $_.Exception.Response }
        $code = if ($response) { [int]$response.StatusCode } else { 0 }
        $body = if ($_.ErrorDetails -and $_.ErrorDetails.Message) { [string]$_.ErrorDetails.Message } else { '' }
        return [pscustomobject]@{ StatusCode = $code; Body = $body; Error = $_.Exception.Message }
    }
}

function Get-BenchKitShareOutcome {
    # Turns an HTTP answer into Sent, Duplicate, Queued or Rejected plus a message (pure).
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][object]$Response)

    $code = [int]$Response.StatusCode
    $said = ''
    if ($Response.Body) {
        try { $said = [string](Get-BenchKitValue ($Response.Body | ConvertFrom-Json) 'error' '') } catch { $said = '' }
        if (-not $said) { $said = [string]$Response.Body }
        $said = ConvertTo-BenchKitShareText -Value $said -Max 200
    }
    $status, $message = switch ($code) {
        { $_ -ge 200 -and $_ -lt 300 } { 'Sent', 'Accepted. It goes public only after the maintainer reviews it.'; break }
        409 { 'Duplicate', 'The server already has this result.'; break }
        0 { 'Queued', "No answer from the server ($($Response.Error)). Kept in the outbox; BenchKit retries on the next run."; break }
        { $_ -in 408, 429 -or $_ -ge 500 } { 'Queued', "The server said $code, try later. $said Kept in the outbox; BenchKit retries on the next run."; break }
        default { 'Rejected', "The server refused it ($code). $said Not kept: sending it again would fail the same way." }
    }
    [pscustomobject]@{ Status = $status; Message = ($message -replace '\s+', ' ').Trim(); StatusCode = $code }
}

function Save-BenchKitOutbox {
    # outbox/<submissionId>.json holds exactly the text that will be sent.
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$Json)

    $dir = Get-BenchKitOutboxPath
    $path = Join-Path -Path $dir -ChildPath "$Id.json"
    if (-not $PSCmdlet.ShouldProcess($path, 'Keep the result in the outbox')) { return }
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText($path, $Json, (New-Object -TypeName Text.UTF8Encoding -ArgumentList $false))
    $path
}

function Get-BenchKitOutboxItem {
    # Queued submissions, oldest first.
    [CmdletBinding()]
    [OutputType([object[]], [array])]
    param()

    $dir = Get-BenchKitOutboxPath
    if (-not (Test-Path -LiteralPath $dir)) { return @() }
    @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File | Where-Object { $_.BaseName -match '^[0-9a-f]{32}$' } | Sort-Object LastWriteTimeUtc)
}

function Read-BenchKitShareChoice {
    <#
    .SYNOPSIS
    The console question after a run: shows the exact JSON, then Share, NotNow or Never.
    Kept apart so tests can mock it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Json, [Parameter(Mandatory)][string]$Endpoint)

    $Host.UI.WriteLine('')
    $Host.UI.WriteLine('This is exactly what Share sends (no account, no IP address kept):')
    $Host.UI.WriteLine($Json)
    $choices = [Management.Automation.Host.ChoiceDescription[]]@(
        (New-Object -TypeName Management.Automation.Host.ChoiceDescription -ArgumentList '&Share', "Send the JSON above to $Endpoint. Accepted results become part of a public dataset."),
        (New-Object -TypeName Management.Automation.Host.ChoiceDescription -ArgumentList '&Not now', 'Send nothing. You can share it later: BenchKit.ps1 share -Path <result>.'),
        (New-Object -TypeName Management.Automation.Host.ChoiceDescription -ArgumentList 'Ne&ver ask', 'Send nothing and stop asking after runs.')
    )
    $pick = $Host.UI.PromptForChoice('Share this result?', 'Help others with the same hardware see what normal looks like.', $choices, 1)
    @('Share', 'NotNow', 'Never')[$pick]
}

function Request-BenchKitRunShare {
    <#
    .SYNOPSIS
    The once-per-run share question in a console. Silent when -Share Never, when nobody
    can answer, when the run was aborted, when no submit URL is set, or when the user
    chose Never ask. Never throws: a run's result is already saved.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Result, [ValidateSet('Ask', 'Never')][string]$Share = 'Ask')

    if ($Share -eq 'Never' -or (Get-BenchKitValue $Result 'status' '') -eq 'Aborted') { return }
    if (-not (Test-BenchKitInteractive) -or -not (Read-BenchKitShareState).askAfterRun) { return }
    try {
        $cfg = Get-BenchKitShareConfig
        if (-not $cfg.Endpoint) { return }
        Test-BenchKitShareEndpoint -Uri $cfg.Endpoint
        $json = ConvertTo-BenchKitShareJson -Result $Result -MaxBytes $cfg.MaxBytes
        switch (Read-BenchKitShareChoice -Json $json -Endpoint $cfg.Endpoint) {
            'Share' {
                foreach ($r in @(Send-BenchKitResult -Path $Result.ResultPath -Confirm:$false)) {
                    if ($r.Status -in 'Sent', 'Duplicate') { Write-Verbose "Shared: $($r.Message)" } else { Write-Warning "Share: $($r.Status). $($r.Message)" }
                }
            }
            'Never' { Set-BenchKitShareAsk -Ask $false -Confirm:$false; Write-Verbose 'BenchKit will not ask to share after runs. Set it back on the GUI Share tab.' }
        }
    }
    catch { Write-Warning "Share skipped: $($_.Exception.Message)" }
}
