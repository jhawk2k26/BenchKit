#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Nothing here touches the real power plan or registry: powercfg is a fake state
# machine, registry tweaks point at Pester's TestRegistry: drive, the undo store
# lives in TestDrive, and the restore point is mocked.

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester block scoping')]
param()

BeforeDiscovery {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $tweakCases = (Get-Content -LiteralPath (Join-Path $repoRoot 'data/tweaks.json') -Raw | ConvertFrom-Json).tweaks |
        ForEach-Object { @{ Tweak = $_; Id = $_.id } }
    $profileCases = Get-ChildItem -Path (Join-Path $repoRoot 'data/profiles') -Filter '*.json' |
        ForEach-Object { @{ Profile = (Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json); Name = $_.Name } }
}

BeforeAll {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $repoRoot 'src/BenchKit/BenchKit.psd1') -Force
    $catalog = (Get-Content -LiteralPath (Join-Path $repoRoot 'data/tweaks.json') -Raw | ConvertFrom-Json).tweaks

    $ultimate = '30b737bf-d48c-4efb-b5f3-f1872a7a0977'
    $high = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
    $balanced = '381b4222-f694-41f0-9685-ff5bb260df2e'
    $sleep = '29f6c1db-86da-48c5-9fdb-f2b67b1f44da'

    # Mock bodies run in this file's scope, so the fake PC is a shared hashtable here.
    $fake = @{}
    function Initialize-FakePc {
        # Personality: scheme GUID -> AC index (0 saver, 1 high, 2 balanced). Unlisted schemes make /qh fail.
        param([string[]]$Schemes, [string]$Active, [hashtable]$Personality = @{})
        $fake.Personality = $Personality
        $fake.Schemes = $Schemes
        $fake.Active = $Active
        $fake.Values = @{}
        $fake.Calls = New-Object System.Collections.Generic.List[string]
    }

    # A test catalog: the real power tweaks plus a registry tweak aimed at TestRegistry:.
    $testCatalog = @($catalog | ForEach-Object { if ($_.kind -ne 'registry') { $_ } else {
        [pscustomobject]@{
            id = 'game-dvr-capture-off'; name = 'Game DVR capture off'; description = 'test'; kind = 'registry'; scope = 'persistent'
            values = @(
                [pscustomobject]@{ path = 'TestRegistry:\GameDVR'; name = 'AppCaptureEnabled'; type = 'DWord'; value = 0 }
                [pscustomobject]@{ path = 'TestRegistry:\GameDVR'; name = 'HistoricalCaptureEnabled'; type = 'DWord'; value = 0 }
            )
        } } })
    $raptor = [pscustomobject]@{ Profile = [pscustomobject]@{ tweaks = @('power-plan-high', 'game-dvr-capture-off', 'no-sleep-during-run', 'no-display-off-during-run') } }
}

AfterAll { Remove-Module BenchKit -ErrorAction SilentlyContinue }

Describe 'tweaks.json' {
    It '<Id> has detect/apply/undo data for its kind' -ForEach $tweakCases {
        foreach ($f in 'id', 'name', 'description', 'kind', 'scope') { $Tweak.PSObject.Properties.Name | Should -Contain $f }
        $Tweak.scope | Should -BeIn 'persistent', 'run'
        switch ($Tweak.kind) {
            'powerPlan' { $Tweak.scheme | Should -Match '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' }
            'powerSetting' {
                $Tweak.subgroup | Should -Match '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
                $Tweak.setting | Should -Match '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
                $Tweak.ac | Should -BeGreaterOrEqual 0
            }
            'registry' {
                foreach ($v in $Tweak.values) {
                    $v.path | Should -Match '^HKCU:\\'
                    $v.type | Should -Be 'DWord'
                }
            }
            default { throw "unknown kind $($Tweak.kind)" }
        }
    }

    It 'never touches Game Bar or Game Mode (rule 7)' {
        foreach ($v in @($catalog | Where-Object kind -eq 'registry' | ForEach-Object { $_.values })) {
            $v.path | Should -Not -Match 'GameBar|Policies'
            $v.name | Should -Not -Match 'GameMode|GameBar|Nexus|GameDVR_Enabled|AllowGameDVR'
        }
    }

    It 'lists power plans before per-plan settings' {
        $kinds = @($catalog.kind)
        $lastPlan = [array]::LastIndexOf($kinds, 'powerPlan')
        $firstSetting = [array]::IndexOf($kinds, 'powerSetting')
        $lastPlan | Should -BeLessThan $firstSetting
    }

    It '<Name> names only known tweaks, at most one power plan' -ForEach $profileCases {
        foreach ($id in @($Profile.tweaks)) { @($catalog.id) | Should -Contain $id }
        @($Profile.tweaks | Where-Object { $_ -like 'power-plan-*' }).Count | Should -BeLessOrEqual 1
    }

    It '<Name>: dual-CCD X3D has no registry tweaks and uses Balanced' -ForEach ($profileCases | Where-Object { $_.Profile.match.x3d -eq 'dual' }) {
        $kinds = @($catalog | Where-Object { $Profile.tweaks -contains $_.id } | ForEach-Object { $_.kind })
        $kinds | Should -Not -Contain 'registry'
        $Profile.tweaks | Should -Contain 'power-plan-balanced'
    }
}

Describe 'powercfg parsing' {
    It 'reads AC and DC from the last two hex values, whatever the language' {
        InModuleScope BenchKit {
            Mock Invoke-BenchKitPowerCfg {
                "GUID des Energieschemas: x`n  Minimale moegliche Einstellung: 0x00000000`n  Maximale moegliche Einstellung: 0xffffffff`n" +
                "  Moegliche Einstellungsschritte: 0x00000001`n  Index der aktuellen Wechselstromeinstellung: 0x00000384`n  Index der aktuellen Gleichstromeinstellung: 0x000000b4`n"
            }
            $v = Get-BenchKitPowerValue -Scheme 'a' -Subgroup 'b' -Setting 'c'
            $v.Ac | Should -Be 900
            $v.Dc | Should -Be 180
        }
    }
}

Describe 'Get, Invoke and Undo' {
    BeforeEach {
        Mock Get-BenchKitRoot -ModuleName BenchKit { (Get-PSDrive TestDrive).Root }
        Mock Get-BenchKitTweakCatalog -ModuleName BenchKit { $testCatalog }
        Mock New-BenchKitRestorePoint -ModuleName BenchKit { [pscustomobject]@{ Status = 'Created'; Description = 'x'; CreationTime = Get-Date } }
        Mock Invoke-BenchKitPowerCfg -ModuleName BenchKit {
            $fp = $fake
            $fp.Calls.Add(($ArgumentList -join ' '))
            $resolve = { param($g) if ($g -eq 'SCHEME_CURRENT') { $fp.Active } else { $g } }
            switch ($ArgumentList[0]) {
                '/getactivescheme' { "Power Scheme GUID: $($fp.Active)  (Active)" }
                '/list' { ($fp.Schemes | ForEach-Object { "Power Scheme GUID: $_  (x)" }) -join "`n" }
                '/query' {
                    $k = "$(& $resolve $ArgumentList[1])|$($ArgumentList[3])"
                    $ac = if ($fp.Values.ContainsKey("$k|ac")) { $fp.Values["$k|ac"] } else { 600 }
                    $dc = if ($fp.Values.ContainsKey("$k|dc")) { $fp.Values["$k|dc"] } else { 300 }
                    "Min: 0x00000000`nMax: 0xffffffff`nInc: 0x00000001`nAC: 0x{0:x8}`nDC: 0x{1:x8}" -f $ac, $dc
                }
                '/qh' {
                    $g = & $resolve $ArgumentList[1]
                    if (-not $fp.Personality.ContainsKey($g)) { throw 'powercfg /qh failed' }
                    "Possible Setting Index: 000`nPossible Setting Index: 001`nAC: 0x{0:x8}`nDC: 0x{0:x8}" -f $fp.Personality[$g]
                }
                '/setacvalueindex' { $fp.Values["$(& $resolve $ArgumentList[1])|$($ArgumentList[3])|ac"] = [int]$ArgumentList[4] }
                '/setdcvalueindex' { $fp.Values["$(& $resolve $ArgumentList[1])|$($ArgumentList[3])|dc"] = [int]$ArgumentList[4] }
                '/setactive' {
                    $g = & $resolve $ArgumentList[1]
                    if ($fp.Schemes -notcontains $g) { throw "no such scheme $g" }
                    $fp.Active = $g
                }
            }
        }
        Initialize-FakePc -Schemes @($ultimate, $balanced, $high) -Active $ultimate
        New-Item -Path 'TestRegistry:\GameDVR' -Force | Out-Null
        New-ItemProperty -Path 'TestRegistry:\GameDVR' -Name 'HistoricalCaptureEnabled' -PropertyType DWord -Value 1 -Force | Out-Null
        Remove-ItemProperty -Path 'TestRegistry:\GameDVR' -Name 'AppCaptureEnabled' -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath (Join-Path $TestDrive 'state') -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'lists the profile tweaks with current state' {
        $list = @(Get-BenchKitTweak -Class $raptor)
        $list.Id | Should -Be @('power-plan-high', 'game-dvr-capture-off', 'no-sleep-during-run', 'no-display-off-during-run')
        ($list | Where-Object Id -eq 'power-plan-high').Status | Should -Be 'NotApplied'
        ($list | Where-Object Id -eq 'game-dvr-capture-off').Current | Should -Match 'AppCaptureEnabled=\(not set\)'
        @(Get-BenchKitTweak -Class $raptor -Scope Run).Count | Should -Be 2
    }

    It 'leaves a plan with the High performance personality alone (Ultimate and copies)' {
        $custom = '11111111-2222-3333-4444-555555555555'
        Initialize-FakePc -Schemes @($custom, $balanced, $high) -Active $custom -Personality @{ $custom = 1 }
        $t = Get-BenchKitTweak -Id 'power-plan-high'
        $t.Status | Should -Be 'Satisfied'
        $t.Current | Should -Match 'same personality'
        $r = Invoke-BenchKitTweak -Id 'power-plan-high' -Confirm:$false
        $r.Status | Should -Be 'AlreadySet'
        $r.Message | Should -Match 'Ultimate'
        Should -Invoke New-BenchKitRestorePoint -ModuleName BenchKit -Times 0
        $fake.Active | Should -Be $custom
    }

    It 'still switches from a Balanced-personality plan, and when the personality cannot be read' {
        Initialize-FakePc -Schemes @($ultimate, $balanced, $high) -Active $balanced -Personality @{ $balanced = 2 }
        (Get-BenchKitTweak -Id 'power-plan-high').Status | Should -Be 'NotApplied'
        Initialize-FakePc -Schemes @($ultimate, $balanced, $high) -Active $ultimate
        (Get-BenchKitTweak -Id 'power-plan-high').Status | Should -Be 'NotApplied'
    }

    It 'never applies the personality rule to Balanced (AMD wants the real plan)' {
        Initialize-FakePc -Schemes @($ultimate, $balanced, $high) -Active $ultimate -Personality @{ $ultimate = 2 }
        (Get-BenchKitTweak -Id 'power-plan-balanced').Status | Should -Be 'NotApplied'
        ($catalog | Where-Object id -eq 'power-plan-balanced').PSObject.Properties.Name | Should -Not -Contain 'satisfiedByPersonality'
    }

    It 'marks High performance Unavailable when Windows does not list it' {
        Initialize-FakePc -Schemes @($balanced) -Active $balanced
        (Get-BenchKitTweak -Id 'power-plan-high').Status | Should -Be 'Unavailable'
        $r = Invoke-BenchKitTweak -Id 'power-plan-high' -Confirm:$false
        $r.Status | Should -Be 'Unavailable'
        Should -Invoke New-BenchKitRestorePoint -ModuleName BenchKit -Times 0
    }

    It '-WhatIf lists the tweaks and changes nothing' {
        $r = @(Invoke-BenchKitTweak -Class $raptor -WhatIf)
        @($r | Where-Object Status -eq 'WhatIf').Count | Should -Be 4
        Should -Invoke New-BenchKitRestorePoint -ModuleName BenchKit -Times 0
        @($fake.Calls | Where-Object { $_ -match '^/set' }) | Should -BeNullOrEmpty
        Test-Path (Join-Path $TestDrive 'state/tweaks.json') | Should -BeFalse
        (Get-ItemProperty 'TestRegistry:\GameDVR').HistoricalCaptureEnabled | Should -Be 1
    }

    It 'applies after a restore point, then undo puts everything back' {
        $r = @(Invoke-BenchKitTweak -Class $raptor -Confirm:$false)
        @($r | Where-Object Status -eq 'Applied').Count | Should -Be 4
        Should -Invoke New-BenchKitRestorePoint -ModuleName BenchKit -Times 1
        $fake.Active | Should -Be $high
        # The sleep timeout was written into the plan that was active after the switch.
        $fake.Values["$high|$sleep|ac"] | Should -Be 0
        (Get-ItemProperty 'TestRegistry:\GameDVR').AppCaptureEnabled | Should -Be 0
        @((Get-Content (Join-Path $TestDrive 'state/tweaks.json') -Raw | ConvertFrom-Json).entries).Count | Should -Be 4
        @(Get-BenchKitTweak -Class $raptor | Where-Object Pending).Count | Should -Be 4

        $u = @(Undo-BenchKitTweak -Confirm:$false)
        $u.Id | Should -Be @('no-display-off-during-run', 'no-sleep-during-run', 'game-dvr-capture-off', 'power-plan-high')
        @($u | Where-Object Status -eq 'Undone').Count | Should -Be 4
        $fake.Active | Should -Be $ultimate
        $fake.Values["$high|$sleep|ac"] | Should -Be 600
        $key = Get-ItemProperty 'TestRegistry:\GameDVR'
        $key.PSObject.Properties.Name | Should -Not -Contain 'AppCaptureEnabled'
        $key.HistoricalCaptureEnabled | Should -Be 1
        @((Get-Content (Join-Path $TestDrive 'state/tweaks.json') -Raw | ConvertFrom-Json).entries).Count | Should -Be 0
    }

    It 'leaves already-set tweaks alone and does not record them' {
        Initialize-FakePc -Schemes @($ultimate, $balanced, $high) -Active $high
        $r = @(Invoke-BenchKitTweak -Id 'power-plan-high', 'no-sleep-during-run' -Confirm:$false)
        ($r | Where-Object Id -eq 'power-plan-high').Status | Should -Be 'AlreadySet'
        ($r | Where-Object Id -eq 'no-sleep-during-run').Status | Should -Be 'Applied'
        @((Get-Content (Join-Path $TestDrive 'state/tweaks.json') -Raw | ConvertFrom-Json).entries.id) | Should -Be @('no-sleep-during-run')
    }

    It 'applies nothing when the restore point fails' {
        Mock New-BenchKitRestorePoint -ModuleName BenchKit { throw 'needs admin' }
        { Invoke-BenchKitTweak -Class $raptor -Confirm:$false } | Should -Throw '*needs admin*'
        @($fake.Calls | Where-Object { $_ -match '^/set' }) | Should -BeNullOrEmpty
        Test-Path (Join-Path $TestDrive 'state/tweaks.json') | Should -BeFalse
    }

    It 'rolls back a tweak that fails halfway and forgets it' {
        Mock Set-BenchKitTweakTarget -ModuleName BenchKit {
            New-ItemProperty -Path 'TestRegistry:\GameDVR' -Name 'AppCaptureEnabled' -PropertyType DWord -Value 0 -Force | Out-Null
            throw 'boom'
        }
        $r = Invoke-BenchKitTweak -Id 'game-dvr-capture-off' -Confirm:$false -WarningAction SilentlyContinue
        $r.Status | Should -Be 'Failed'
        (Get-ItemProperty 'TestRegistry:\GameDVR').PSObject.Properties.Name | Should -Not -Contain 'AppCaptureEnabled'
        @((Get-Content (Join-Path $TestDrive 'state/tweaks.json') -Raw | ConvertFrom-Json).entries).Count | Should -Be 0
    }

    It 'undo -WhatIf changes nothing' {
        Invoke-BenchKitTweak -Class $raptor -Confirm:$false | Out-Null
        $u = @(Undo-BenchKitTweak -WhatIf)
        @($u | Where-Object Status -eq 'WhatIf').Count | Should -Be 4
        $fake.Active | Should -Be $high
    }
}

Describe 'New-BenchKitRestorePoint' {
    BeforeEach {
        Mock Test-BenchKitAdmin -ModuleName BenchKit { $true }
        Mock Invoke-CimMethod -ModuleName BenchKit { [pscustomobject]@{ ReturnValue = 0 } }
    }

    It '-WhatIf does nothing' {
        (New-BenchKitRestorePoint -WhatIf).Status | Should -Be 'WhatIf'
        Should -Invoke Invoke-CimMethod -ModuleName BenchKit -Times 0
    }

    It 'refuses without elevation' {
        Mock Test-BenchKitAdmin -ModuleName BenchKit { $false }
        { New-BenchKitRestorePoint -Confirm:$false } | Should -Throw '*elevated*'
        Should -Invoke Invoke-CimMethod -ModuleName BenchKit -Times 0
    }

    It 'reuses a restore point from the last 24 hours' {
        Mock Get-BenchKitLatestRestorePoint -ModuleName BenchKit { [pscustomobject]@{ Description = 'old'; SequenceNumber = 7; CreationTime = (Get-Date).AddHours(-2) } }
        (New-BenchKitRestorePoint -Confirm:$false).Status | Should -Be 'Reused'
        Should -Invoke Invoke-CimMethod -ModuleName BenchKit -Times 1 -ParameterFilter { $MethodName -eq 'Enable' }
        Should -Invoke Invoke-CimMethod -ModuleName BenchKit -Times 0 -ParameterFilter { $MethodName -eq 'CreateRestorePoint' }
    }

    It 'creates one and checks that it exists' {
        $script:RpCalls = 0
        Mock Get-BenchKitLatestRestorePoint -ModuleName BenchKit {
            $script:RpCalls++
            if ($script:RpCalls -eq 1) { [pscustomobject]@{ Description = 'old'; SequenceNumber = 7; CreationTime = (Get-Date).AddDays(-3) } }
            else { [pscustomobject]@{ Description = 'BenchKit: before tweaks'; SequenceNumber = 8; CreationTime = Get-Date } }
        }
        $rp = New-BenchKitRestorePoint -Confirm:$false
        $rp.Status | Should -Be 'Created'
        $rp.SequenceNumber | Should -Be 8
    }

    It 'waits for a new restore point that shows up late' {
        Mock Start-Sleep -ModuleName BenchKit { }
        $script:RpCalls = 0
        Mock Get-BenchKitLatestRestorePoint -ModuleName BenchKit {
            $script:RpCalls++
            if ($script:RpCalls -le 3) { [pscustomobject]@{ Description = 'old'; SequenceNumber = 7; CreationTime = (Get-Date).AddDays(-3) } }
            else { [pscustomobject]@{ Description = 'BenchKit: before tweaks'; SequenceNumber = 8; CreationTime = Get-Date } }
        }
        (New-BenchKitRestorePoint -Confirm:$false).Status | Should -Be 'Created'
        Should -Invoke Start-Sleep -ModuleName BenchKit -Times 2 -Exactly
    }

    It 'throws when Windows says success but made nothing' {
        Mock Start-Sleep -ModuleName BenchKit { }
        Mock Get-BenchKitLatestRestorePoint -ModuleName BenchKit { [pscustomobject]@{ Description = 'old'; SequenceNumber = 7; CreationTime = (Get-Date).AddDays(-3) } }
        { New-BenchKitRestorePoint -Confirm:$false } | Should -Throw '*no new restore point*'
    }
}
