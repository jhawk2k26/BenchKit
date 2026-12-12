function Invoke-BenchKitTweak {
    <#
    .SYNOPSIS
    Applies tweaks: lists them, creates a restore point, saves what was there
    before, then changes each one. Undo with Undo-BenchKitTweak.

    .DESCRIPTION
    Prompts once with the full list (ConfirmImpact High). -WhatIf shows the list
    and changes nothing. Needs an elevated session for the restore point; no tweak
    is applied if the restore point fails. Tweaks already set are left alone and
    are not recorded, so undo never touches them.

    .EXAMPLE
    Invoke-BenchKitTweak -WhatIf

    .EXAMPLE
    Invoke-BenchKitTweak -Scope Run -Confirm:$false
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High', DefaultParameterSetName = 'Profile')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Id')]
        [string[]]$Id,

        [Parameter(ParameterSetName = 'Profile')]
        [object]$Class,

        [ValidateSet('All', 'Persistent', 'Run')]
        [string]$Scope = 'All'
    )

    $select = @{ Scope = $Scope }
    if ($PSCmdlet.ParameterSetName -eq 'Id') { $select.Id = $Id } elseif ($Class) { $select.Class = $Class }
    $tweaks = @(Get-BenchKitTweak @select)

    $todo = @($tweaks | Where-Object { $_.Status -eq 'NotApplied' })
    foreach ($t in @($tweaks | Where-Object { $_.Status -ne 'NotApplied' })) {
        $msg = switch ($t.Status) {
            'Applied' { 'Already set; left alone.' }
            'Satisfied' { 'The active plan already has this personality (for example Ultimate Performance); left alone.' }
            'Unavailable' { 'Not available on this PC.' }
            default { 'Could not read the current state; left alone.' }
        }
        [pscustomobject]@{ Id = $t.Id; Name = $t.Name; Status = $(if ($t.Status -in 'Applied', 'Satisfied') { 'AlreadySet' } else { $t.Status }); Message = $msg }
    }
    if (-not $todo) { return }

    $list = ($todo | ForEach-Object { "$($_.Name) [$($_.Current) -> $($_.Target)]" }) -join '; '
    if (-not $PSCmdlet.ShouldProcess('this PC', "Create a restore point, then apply $($todo.Count) tweak(s): $list")) {
        foreach ($t in $todo) { [pscustomobject]@{ Id = $t.Id; Name = $t.Name; Status = 'WhatIf'; Message = "$($t.Current) -> $($t.Target)" } }
        return
    }

    $rp = New-BenchKitRestorePoint -Confirm:$false
    Write-Verbose "Restore point $($rp.Status): $($rp.Description) $($rp.CreationTime)"

    $store = New-Object -TypeName System.Collections.Generic.List[object]
    foreach ($e in (Read-BenchKitTweakStore)) { $store.Add($e) }

    foreach ($t in $todo) {
        $def = $t.Definition
        try {
            # Re-detect: an earlier tweak in this batch (a plan switch) can change what is current.
            $state = Get-BenchKitTweakState -Tweak $def
            if ($state.Status -ne 'NotApplied') {
                [pscustomobject]@{ Id = $t.Id; Name = $t.Name; Status = $(if ($state.Status -in 'Applied', 'Satisfied') { 'AlreadySet' } else { $state.Status }); Message = 'Left alone.' }
                continue
            }
            $recorded = $false
            if (-not ($store | Where-Object { $_.id -eq $def.id })) {
                $store.Add([pscustomobject]@{ id = $def.id; appliedAt = (Get-Date).ToString('o'); saved = $state.Saved })
                Write-BenchKitTweakStore -Entries $store.ToArray() -Confirm:$false
                $recorded = $true
            }
            try { Set-BenchKitTweakTarget -Tweak $def -Confirm:$false }
            catch {
                # Put back what we can, and forget the entry so a later undo does not repeat it.
                try { Restore-BenchKitTweakState -Tweak $def -Saved $state.Saved -Confirm:$false } catch { Write-Warning "$($t.Name): rollback failed: $($_.Exception.Message)" }
                if ($recorded) {
                    [void]$store.RemoveAt($store.Count - 1)
                    Write-BenchKitTweakStore -Entries $store.ToArray() -Confirm:$false
                }
                throw
            }
            [pscustomobject]@{ Id = $t.Id; Name = $t.Name; Status = 'Applied'; Message = "$($state.Current) -> $($state.Target)" }
        }
        catch {
            Write-Warning "$($t.Name): $($_.Exception.Message)"
            [pscustomobject]@{ Id = $t.Id; Name = $t.Name; Status = 'Failed'; Message = $_.Exception.Message }
        }
    }
}
