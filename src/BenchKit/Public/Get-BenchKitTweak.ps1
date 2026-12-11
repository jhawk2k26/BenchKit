function Get-BenchKitTweak {
    <#
    .SYNOPSIS
    Lists tweaks with their current state. By default, the tweaks your hardware
    class's profile names (data/profiles); -All lists the whole data/tweaks.json.

    .PARAMETER Id
    Only these tweak ids, whatever the profile says.

    .PARAMETER Class
    A class from Get-BenchKitClass. Detected when omitted.

    .PARAMETER Scope
    persistent tweaks stay until undone; run tweaks are meant to last one run.

    .PARAMETER NoStatus
    Skip detection (fast; Status is Unknown).

    .EXAMPLE
    Get-BenchKitTweak | Format-Table Id, Status, Current, Target, Pending
    #>
    [CmdletBinding(DefaultParameterSetName = 'Profile')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Id')]
        [string[]]$Id,

        [Parameter(Mandatory, ParameterSetName = 'All')]
        [switch]$All,

        [Parameter(ParameterSetName = 'Profile')]
        [object]$Class,

        [ValidateSet('All', 'Persistent', 'Run')]
        [string]$Scope = 'All',

        [switch]$NoStatus
    )

    $catalog = @(Get-BenchKitTweakCatalog)
    if ($All) { $wanted = @($catalog.id) }
    elseif ($Id) { $wanted = @($Id) }
    else {
        if (-not $Class) { $Class = Get-BenchKitClass }
        $wanted = @($Class.Profile.tweaks | Where-Object { $_ })
    }
    foreach ($missing in @($wanted | Where-Object { $catalog.id -notcontains $_ })) {
        Write-Error "Unknown tweak id '$missing'. Known ids: $($catalog.id -join ', ')"
    }
    # Catalog order, not request order: power plans must change before per-plan settings.
    $tweaks = @($catalog | Where-Object { $wanted -contains $_.id })
    if ($Scope -ne 'All') { $tweaks = @($tweaks | Where-Object { $_.scope -eq $Scope.ToLowerInvariant() }) }

    $pending = @((Read-BenchKitTweakStore) | ForEach-Object { $_.id })
    foreach ($t in $tweaks) {
        $state = [pscustomobject]@{ Status = 'Unknown'; Current = $null; Target = $null }
        if (-not $NoStatus) {
            try { $state = Get-BenchKitTweakState -Tweak $t }
            catch {
                Write-Warning "$($t.name): $($_.Exception.Message)"
                $state = [pscustomobject]@{ Status = 'Unknown'; Current = $null; Target = $null }
            }
        }
        [pscustomobject]@{
            Id          = $t.id
            Name        = $t.name
            Kind        = $t.kind
            Scope       = $t.scope
            Description = $t.description
            Status      = $state.Status
            Current     = $state.Current
            Target      = $state.Target
            Pending     = $pending -contains $t.id
            Definition  = $t
        }
    }
}
