# The Share tab and the share offer on the Run tab. The tab shows the exact JSON for the
# run picked on the Report tab (ConvertTo-BenchKitShare); Share sends that run with
# Send-BenchKitResult in a job after one more yes. Nothing here needs WPF types.

function Get-BenchKitGuiShareScript {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][ValidateSet('Send', 'Outbox')][string]$Name)

    switch ($Name) {
        'Send' { 'param([string]$Path) Send-BenchKitResult -Path $Path -Confirm:$false' }
        'Outbox' { 'param() Send-BenchKitOutbox -Confirm:$false' }
    }
}

function Update-BenchKitGuiShare {
    <#
    .SYNOPSIS
    Shows the share JSON for a result (or explains why there is none) and the endpoint,
    outbox and already-shared status. Without -Path, keeps the result shown now.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only refreshes in-memory GUI text; changes nothing on the system')]
    [CmdletBinding()]
    param([string]$Path)

    $gui = $script:BenchKitGui
    $c = $gui.Controls
    if (-not $gui.ContainsKey('Share') -or -not $gui.Share) { $gui.Share = @{ Path = $null; Json = $null; Id = $null } }
    if ($Path) { $gui.Share = @{ Path = $Path; Json = $null; Id = $null } }
    $share = $gui.Share
    $title = 'Pick a run on the Report tab.'
    $body = ''
    if ($share.Path) {
        try {
            $result = Get-BenchKitResult -Path $share.Path
            $title = 'Run {0}, {1}, {2}' -f (ConvertTo-BenchKitGuiLocalTime (Get-BenchKitValue $result 'startedAt' $null)), (Get-BenchKitValue (Get-BenchKitValue $result 'recipe' $null) 'id' ''), (Get-BenchKitValue $result 'status' '')
            if ((Get-BenchKitValue $result 'status' '') -eq 'Aborted') { $body = 'Aborted runs are not shared: they say nothing about what is normal.' }
            else {
                $share.Json = ConvertTo-BenchKitShare -Path $share.Path
                $share.Id = Get-BenchKitShareId -Result $result
                $body = $share.Json
            }
        }
        catch { $body = "This run cannot be shared: $($_.Exception.Message)" }
    }
    if ($c['ShareResultText']) { $c['ShareResultText'].Text = $title }
    if ($c['ShareJson']) { $c['ShareJson'].Text = $body }
    if ($c['ShareStatusText']) { $c['ShareStatusText'].Text = Get-BenchKitGuiShareStatus -Id $share.Id }
}

function Get-BenchKitGuiShareStatus {
    # One line: where Share sends, what waits in the outbox, whether this run went already.
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Id)

    $cfg = Get-BenchKitShareConfig
    $parts = @(if ($cfg.Endpoint) { "Sends to $($cfg.Endpoint)." } else { 'Sharing is not live yet: no submit URL is set, so Share will tell you and send nothing.' })
    $waiting = @(Get-BenchKitOutboxItem).Count
    if ($waiting) { $parts += "$waiting result(s) wait in the outbox." }
    if ($Id) {
        $sent = @((Read-BenchKitShareState).sent | Where-Object { $_.submissionId -eq $Id })
        if ($sent) { $parts += "This run was shared on $($sent[-1].sentAt)." }
        elseif (Test-Path -LiteralPath (Join-Path -Path (Get-BenchKitOutboxPath) -ChildPath "$Id.json")) { $parts += 'This run is in the outbox.' }
    }
    $parts -join ' '
}

function Invoke-BenchKitGuiShare {
    <#
    .SYNOPSIS
    Share tab and share offer actions: Status, Select, Send, Outbox, Ask, Offer, Review, Dismiss.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Status', 'Select', 'Send', 'Outbox', 'Ask', 'Offer', 'Review', 'Dismiss')][string]$Action,
        [string]$Path
    )

    $gui = $script:BenchKitGui
    $c = $gui.Controls
    switch ($Action) {
        'Status' {
            if ($c['ShareAskAfterRun']) { $c['ShareAskAfterRun'].IsChecked = (Read-BenchKitShareState).askAfterRun }
            Update-BenchKitGuiShare
        }
        'Select' {
            $picked = @(Get-BenchKitGuiSelectedResult)
            if ($picked) { Update-BenchKitGuiShare -Path $picked[-1] }
        }
        'Ask' {
            $ask = [bool](Get-BenchKitGuiValue -Name 'ShareAskAfterRun' -Default $true)
            Set-BenchKitShareAsk -Ask $ask -Confirm:$false
            Write-BenchKitGuiLog $(if ($ask) { 'BenchKit will offer to share after each run.' } else { 'BenchKit will not offer to share after runs.' })
        }
        'Offer' {
            # After a finished run: load its JSON and show the offer on the Run tab, once.
            if (-not $Path -or -not (Read-BenchKitShareState).askAfterRun) { return }
            Update-BenchKitGuiShare -Path $Path
            if (-not $gui.Share.Json) { return }
            if ($c['SharePromptPanel']) { $c['SharePromptPanel'].Visibility = 'Visible' }
            Write-BenchKitGuiLog 'Share this result? Review the exact JSON on the Share tab first; nothing is sent until you press Share.'
        }
        'Review' {
            if ($c['SharePromptPanel']) { $c['SharePromptPanel'].Visibility = 'Collapsed' }
            if ($c['TabShare']) { $c['TabShare'].IsSelected = $true }
        }
        'Dismiss' { if ($c['SharePromptPanel']) { $c['SharePromptPanel'].Visibility = 'Collapsed' } }
        'Outbox' {
            [void](Invoke-BenchKitGuiJob -Name 'Send outbox' -Script (Get-BenchKitGuiShareScript -Name Outbox) -OnDone {
                    param($Results)
                    if (-not $Results) { Write-BenchKitGuiLog '  The outbox is empty.' }
                    Write-BenchKitGuiRow -Row $Results
                    Update-BenchKitGuiShare
                })
        }
        'Send' {
            $share = if ($gui.ContainsKey('Share')) { $gui.Share } else { $null }
            if (-not $share -or -not $share.Json) { Write-BenchKitGuiLog 'Pick a finished run on the Report tab first; its JSON shows on the Share tab.'; return }
            $endpoint = (Get-BenchKitShareConfig).Endpoint
            try { Test-BenchKitShareEndpoint -Uri $endpoint } catch { Write-BenchKitGuiLog $_.Exception.Message; return }
            $question = "Send the JSON shown on the Share tab to`n$endpoint ?`n`nIt holds no notes, paths, names or addresses. The server keeps only this JSON (no IP address, no account). Once the maintainer accepts it, it is part of a public dataset and cannot be taken back."
            if (-not (Show-BenchKitGuiConfirm -Message $question -Title 'Share result')) { return }
            if ($c['SharePromptPanel']) { $c['SharePromptPanel'].Visibility = 'Collapsed' }
            [void](Invoke-BenchKitGuiJob -Name 'Share result' -Script (Get-BenchKitGuiShareScript -Name Send) -Arguments @{ Path = $share.Path } -OnDone {
                    param($Results)
                    Write-BenchKitGuiRow -Row $Results
                    Update-BenchKitGuiShare
                })
        }
    }
}
