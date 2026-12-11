function Undo-BenchKitTweak {
    <#
    .SYNOPSIS
    Puts back what BenchKit changed, newest first, from the undo store
    (state/tweaks.json). Supports -WhatIf and -Confirm.

    .PARAMETER Id
    Only these tweak ids.

    .PARAMETER Scope
    Only persistent or only run tweaks.

    .EXAMPLE
    Undo-BenchKitTweak -WhatIf

    .EXAMPLE
    Undo-BenchKitTweak -Scope Run -Confirm:$false
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType([pscustomobject])]
    param(
        [string[]]$Id,

        [ValidateSet('All', 'Persistent', 'Run')]
        [string]$Scope = 'All'
    )

    $catalog = Get-BenchKitTweakCatalog
    $store = New-Object -TypeName System.Collections.Generic.List[object]
    foreach ($e in (Read-BenchKitTweakStore)) { $store.Add($e) }

    $selected = @($store | Where-Object {
            $entry = $_
            $def = $catalog | Where-Object { $_.id -eq $entry.id }
            (-not $Id -or $Id -contains $entry.id) -and ($Scope -eq 'All' -or ($def -and $def.scope -eq $Scope.ToLowerInvariant()))
        })
    [array]::Reverse($selected)
    if (-not $selected) { return }

    $names = ($selected | ForEach-Object {
            $entry = $_
            $def = $catalog | Where-Object { $_.id -eq $entry.id }
            if ($def) { $def.name } else { $entry.id }
        }) -join '; '
    if (-not $PSCmdlet.ShouldProcess('this PC', "Undo $($selected.Count) tweak(s): $names")) {
        foreach ($e in $selected) { [pscustomobject]@{ Id = $e.id; Status = 'WhatIf'; Message = 'Would restore the saved state.' } }
        return
    }

    foreach ($e in $selected) {
        $def = $catalog | Where-Object { $_.id -eq $e.id }
        if (-not $def) {
            Write-Warning "Tweak '$($e.id)' is no longer in data/tweaks.json; its undo entry is kept in state/tweaks.json."
            [pscustomobject]@{ Id = $e.id; Status = 'Failed'; Message = 'Unknown tweak id.' }
            continue
        }
        try {
            Restore-BenchKitTweakState -Tweak $def -Saved $e.saved -Confirm:$false
            [void]$store.Remove($e)
            Write-BenchKitTweakStore -Entries $store.ToArray() -Confirm:$false
            [pscustomobject]@{ Id = $e.id; Status = 'Undone'; Message = $def.name }
        }
        catch {
            Write-Warning "$($def.name): $($_.Exception.Message)"
            [pscustomobject]@{ Id = $e.id; Status = 'Failed'; Message = $_.Exception.Message }
        }
    }
}
