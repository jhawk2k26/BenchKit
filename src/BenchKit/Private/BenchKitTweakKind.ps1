# Detect, apply and undo for each tweak kind in data/tweaks.json.
# Detect returns the undo record ("Saved") so apply can store it before changing anything.

function Get-BenchKitTweakState {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [object]$Tweak
    )

    switch ($Tweak.kind) {
        'powerPlan' {
            $target = $Tweak.scheme.ToLowerInvariant()
            $active = Get-BenchKitActiveScheme
            $listed = (Invoke-BenchKitPowerCfg -ArgumentList @('/list')) -match [regex]::Escape($target)
            $status = if ($active -eq $target) { 'Applied' } elseif ($listed) { 'NotApplied' } else { 'Unavailable' }
            $current = $active
            if ($status -ne 'Applied' -and $null -ne $Tweak.PSObject.Properties['satisfiedByPersonality']) {
                # A plan copied from High performance or Ultimate keeps that personality; leave it alone.
                $personality = Get-BenchKitSchemePersonality -Scheme $active
                if ($null -ne $personality -and $personality -eq [uint32]$Tweak.satisfiedByPersonality) {
                    $status = 'Satisfied'
                    $current = "$active (same personality)"
                }
            }
            [pscustomobject]@{ Status = $status; Current = $current; Target = $target; Saved = [pscustomobject]@{ scheme = $active } }
        }
        'powerSetting' {
            $scheme = Get-BenchKitActiveScheme
            $now = Get-BenchKitPowerValue -Scheme $scheme -Subgroup $Tweak.subgroup -Setting $Tweak.setting
            $hasDc = $null -ne $Tweak.PSObject.Properties['dc']
            $applied = ($now.Ac -eq [uint32]$Tweak.ac) -and (-not $hasDc -or $now.Dc -eq [uint32]$Tweak.dc)
            $saved = [pscustomobject]@{ scheme = $scheme; ac = $now.Ac }
            if ($hasDc) { $saved | Add-Member -NotePropertyName dc -NotePropertyValue $now.Dc }
            $current = if ($hasDc) { "AC $($now.Ac)s, DC $($now.Dc)s" } else { "AC $($now.Ac)s" }
            $target = if ($hasDc) { "AC $($Tweak.ac)s, DC $($Tweak.dc)s" } else { "AC $($Tweak.ac)s" }
            [pscustomobject]@{ Status = $(if ($applied) { 'Applied' } else { 'NotApplied' }); Current = $current; Target = $target; Saved = $saved }
        }
        'registry' {
            $records = foreach ($v in $Tweak.values) { Get-BenchKitRegistryValue -Path $v.path -Name $v.name }
            $records = @($records)
            $applied = $true
            for ($i = 0; $i -lt $records.Count; $i++) {
                if (-not $records[$i].existed -or "$($records[$i].value)" -ne "$($Tweak.values[$i].value)") { $applied = $false }
            }
            $current = ($records | ForEach-Object { if ($_.existed) { "$($_.name)=$($_.value)" } else { "$($_.name)=(not set)" } }) -join ', '
            $target = ($Tweak.values | ForEach-Object { "$($_.name)=$($_.value)" }) -join ', '
            [pscustomobject]@{ Status = $(if ($applied) { 'Applied' } else { 'NotApplied' }); Current = $current; Target = $target; Saved = [pscustomobject]@{ values = $records } }
        }
        default { throw "Unknown tweak kind '$($Tweak.kind)' in tweak '$($Tweak.id)'." }
    }
}

function Set-BenchKitTweakTarget {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [object]$Tweak
    )

    if (-not $PSCmdlet.ShouldProcess($Tweak.name, 'Apply')) { return }
    switch ($Tweak.kind) {
        'powerPlan' { Invoke-BenchKitPowerCfg -ArgumentList @('/setactive', $Tweak.scheme) | Out-Null }
        'powerSetting' {
            $scheme = Get-BenchKitActiveScheme
            Set-BenchKitPowerValue -Scheme $scheme -Subgroup $Tweak.subgroup -Setting $Tweak.setting -Ac $Tweak.ac -Dc $(if ($null -ne $Tweak.PSObject.Properties['dc']) { $Tweak.dc } else { $null })
        }
        'registry' {
            foreach ($v in $Tweak.values) {
                if (-not (Test-Path -LiteralPath $v.path)) { New-Item -Path $v.path | Out-Null }
                New-ItemProperty -LiteralPath $v.path -Name $v.name -PropertyType $v.type -Value $v.value -Force | Out-Null
            }
        }
        default { throw "Unknown tweak kind '$($Tweak.kind)' in tweak '$($Tweak.id)'." }
    }
}

function Restore-BenchKitTweakState {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][object]$Tweak,
        [Parameter(Mandatory)][object]$Saved
    )

    if (-not $PSCmdlet.ShouldProcess($Tweak.name, 'Undo')) { return }
    switch ($Tweak.kind) {
        'powerPlan' { Invoke-BenchKitPowerCfg -ArgumentList @('/setactive', $Saved.scheme) | Out-Null }
        'powerSetting' {
            Set-BenchKitPowerValue -Scheme $Saved.scheme -Subgroup $Tweak.subgroup -Setting $Tweak.setting -Ac $Saved.ac -Dc $(if ($null -ne $Saved.PSObject.Properties['dc']) { $Saved.dc } else { $null })
        }
        'registry' {
            foreach ($r in @($Saved.values)) {
                if ($r.existed) {
                    if (-not (Test-Path -LiteralPath $r.path)) { New-Item -Path $r.path | Out-Null }
                    New-ItemProperty -LiteralPath $r.path -Name $r.name -PropertyType $r.kind -Value $r.value -Force | Out-Null
                }
                elseif ((Test-Path -LiteralPath $r.path) -and $null -ne (Get-ItemProperty -LiteralPath $r.path -Name $r.name -ErrorAction SilentlyContinue)) {
                    Remove-ItemProperty -LiteralPath $r.path -Name $r.name
                }
            }
        }
        default { throw "Unknown tweak kind '$($Tweak.kind)' in tweak '$($Tweak.id)'." }
    }
}

function Get-BenchKitRegistryValue {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name
    )

    $record = [pscustomobject]@{ path = $Path; name = $Name; existed = $false; value = $null; kind = $null }
    if (Test-Path -LiteralPath $Path) {
        $key = Get-Item -LiteralPath $Path
        if ($key.GetValueNames() -contains $Name) {
            $record.existed = $true
            $record.value = $key.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
            $record.kind = $key.GetValueKind($Name).ToString()
        }
    }
    $record
}

function Set-BenchKitPowerValue {
    # Writes AC (and DC when given) into a scheme, then re-applies the active scheme so the change takes effect.
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Scheme,
        [Parameter(Mandatory)][string]$Subgroup,
        [Parameter(Mandatory)][string]$Setting,
        [Parameter(Mandatory)][uint32]$Ac,
        [object]$Dc
    )

    if (-not $PSCmdlet.ShouldProcess("power setting $Setting in plan $Scheme", 'Write')) { return }
    Invoke-BenchKitPowerCfg -ArgumentList @('/setacvalueindex', $Scheme, $Subgroup, $Setting, "$Ac") | Out-Null
    if ($null -ne $Dc) { Invoke-BenchKitPowerCfg -ArgumentList @('/setdcvalueindex', $Scheme, $Subgroup, $Setting, "$([uint32]$Dc)") | Out-Null }
    Invoke-BenchKitPowerCfg -ArgumentList @('/setactive', 'SCHEME_CURRENT') | Out-Null
}
