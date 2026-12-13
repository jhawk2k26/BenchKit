#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Runs that never finished: a crash (John's overclock on 2026-12-12 took the PC down during
# y-cruncher stress and left a run tweak applied), a killed BenchKit, and a run still alive.
# Event log reads and tweak undo are mocked; files go to TestDrive.

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester block scoping')]
param()

BeforeAll {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $repoRoot 'src/BenchKit/BenchKit.psd1') -Force
    $schemaText = Get-Content -LiteralPath (Join-Path $repoRoot 'schema/result.schema.json') -Raw

    function Add-TestProgress {
        # Writes results/<Stamp>/progress.json as a run would, then fakes its owner process.
        param([string]$Stamp, [int]$OwnerPid = 999999, [string]$OwnerStart = '2026-12-12T05:00:00.0000000Z')
        $dir = Join-Path (Join-Path (Get-PSDrive TestDrive).Root 'root/results') $Stamp
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $file = Join-Path $dir 'progress.json'
        InModuleScope BenchKit -Parameters @{ File = $file } {
            param($File)
            $plan = [pscustomobject]@{ Id = 'quick'; Name = 'Quick'; Overridden = $false; Steps = @(1, 2, 3, 4) }
            $class = [pscustomobject]@{ Id = 'intel-raptor-lake'; Name = 'Raptor'; Hardware = [pscustomobject]@{ CpuName = 'Test CPU' } }
            $done = [pscustomobject]@{ id = 'yc-bench'; name = 'y-cruncher 1b'; kind = 'ycruncher-bench'; tool = 'ycruncher'; settings = [pscustomobject]@{}; status = 'Pass'; score = [pscustomobject]@{ value = 42.7; unit = 's'; higherIsBetter = $false }; exitCode = 0; durationSec = 43; message = '' }
            $sensor = [pscustomobject]@{ PeakCpuTempC = 91.5; PeakGpuTempC = $null }
            Write-BenchKitRunProgress -Path $File -Started ([datetime]'2026-12-12T05:49:15Z') -Plan $plan -Class $class -Steps @($done) -CurrentStep ([pscustomobject]@{ id = 'yc-stress'; name = 'y-cruncher stress (5 min)' }) -Sensor $sensor -Notes 'oc test'
        }
        $p = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        $p.processId = $OwnerPid
        $p.processStart = $OwnerStart
        $p | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $file -Encoding UTF8
        $file
    }
}

AfterAll { Remove-Module BenchKit -ErrorAction SilentlyContinue }

Describe 'Recovering runs that never finished' {
    BeforeEach {
        $root = Join-Path (Get-PSDrive TestDrive).Root 'root'
        Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Path (Join-Path $root 'results') -Force | Out-Null
        Copy-Item -Path (Join-Path $repoRoot 'data') -Destination $root -Recurse
        Mock Get-BenchKitRoot -ModuleName BenchKit { Join-Path (Get-PSDrive TestDrive).Root 'root' }
        Mock Get-BenchKitWheaEvent -ModuleName BenchKit { [pscustomobject]@{ Readable = $true; Events = @() } }
        Mock Get-BenchKitUnexpectedShutdown -ModuleName BenchKit { $null }
        Mock Undo-BenchKitTweak -ModuleName BenchKit { [pscustomobject]@{ Id = 'no-display-off-during-run'; Status = 'Undone'; Message = 'Display' } }
    }

    It 'saves a crashed run as Fail, with the step it died in and what finished before' {
        Mock Get-BenchKitUnexpectedShutdown -ModuleName BenchKit { [pscustomobject]@{ TimeCreated = [datetime]'2026-12-12T06:03:00Z' } }
        $file = Add-TestProgress -Stamp '20261212-004915'
        $lines = @(InModuleScope BenchKit { Resolve-BenchKitInterruptedRun })
        $lines[0] | Should -Match 'never finished: saved as 20261212-004915\.json, status Fail'
        Test-Path -LiteralPath $file | Should -BeFalse
        $r = Get-BenchKitResult -Path (Join-Path $root 'results/20261212-004915.json')
        $r.status | Should -Be 'Fail'
        $r.reasons[0] | Should -Match "unexpectedly during step 'yc-stress'"
        $r.interrupted.step | Should -Be 'yc-stress'
        $r.interrupted.unexpectedShutdown | Should -BeTrue
        @($r.steps).id | Should -Be 'yc-bench'
        $r.sensors.peakCpuTempC | Should -Be 91.5
        $r.notes | Should -Be 'oc test'
        Test-Path -LiteralPath (Join-Path $root 'results/20261212-004915.html') | Should -BeTrue
    }

    It 'counts WHEA errors logged up to 10 minutes after the crash, not later ones' {
        Mock Get-BenchKitUnexpectedShutdown -ModuleName BenchKit { [pscustomobject]@{ TimeCreated = [datetime]'2026-12-12T06:03:00Z' } }
        Mock Get-BenchKitWheaEvent -ModuleName BenchKit {
            [pscustomobject]@{ Readable = $true; Events = @(
                    [pscustomobject]@{ time = '2026-12-12T06:05:00.0000000Z'; id = 1; level = 'Error'; message = 'fatal at boot' },
                    [pscustomobject]@{ time = '2026-12-12T09:00:00.0000000Z'; id = 19; level = 'Warning'; message = 'much later' }) }
        }
        Add-TestProgress -Stamp '20261212-004915' | Out-Null
        InModuleScope BenchKit { Resolve-BenchKitInterruptedRun } | Out-Null
        $r = Get-BenchKitResult -Path (Join-Path $root 'results/20261212-004915.json')
        $r.whea.count | Should -Be 1
        $r.whea.events[0].message | Should -Be 'fatal at boot'
    }

    It 'saves a killed run (no Windows crash) as Aborted' {
        Add-TestProgress -Stamp '20261212-112110' | Out-Null
        InModuleScope BenchKit { Resolve-BenchKitInterruptedRun } | Out-Null
        $r = Get-BenchKitResult -Path (Join-Path $root 'results/20261212-112110.json')
        $r.status | Should -Be 'Aborted'
        $r.reasons[0] | Should -Match 'closed, or the process was killed'
        $r.interrupted.unexpectedShutdown | Should -BeFalse
    }

    It 'leaves a run that is still going alone, and its tweaks with it' {
        $me = Get-Process -Id $PID
        $file = Add-TestProgress -Stamp '20261212-120000' -OwnerPid $PID -OwnerStart $me.StartTime.ToUniversalTime().ToString('o')
        New-Item -ItemType Directory -Path (Join-Path $root 'state') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $root 'state/tweaks.json') -Value '{ "schemaVersion": 1, "entries": [ { "id": "no-display-off-during-run", "appliedAt": "x", "saved": { "scheme": "s", "ac": 900 } } ] }'
        @(InModuleScope BenchKit { Resolve-BenchKitInterruptedRun }).Count | Should -Be 0
        Test-Path -LiteralPath $file | Should -BeTrue
        Should -Invoke Undo-BenchKitTweak -ModuleName BenchKit -Times 0 -Exactly
    }

    It 'undoes run tweaks left in the undo store, and only when some are there' {
        @(InModuleScope BenchKit { Resolve-BenchKitInterruptedRun }).Count | Should -Be 0
        Should -Invoke Undo-BenchKitTweak -ModuleName BenchKit -Times 0 -Exactly
        New-Item -ItemType Directory -Path (Join-Path $root 'state') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $root 'state/tweaks.json') -Value '{ "schemaVersion": 1, "entries": [ { "id": "game-dvr-capture-off", "appliedAt": "x", "saved": {} } ] }'
        @(InModuleScope BenchKit { Resolve-BenchKitInterruptedRun }).Count | Should -Be 0
        Should -Invoke Undo-BenchKitTweak -ModuleName BenchKit -Times 0 -Exactly
        Set-Content -LiteralPath (Join-Path $root 'state/tweaks.json') -Value '{ "schemaVersion": 1, "entries": [ { "id": "no-display-off-during-run", "appliedAt": "x", "saved": { "scheme": "s", "ac": 900 } } ] }'
        $lines = @(InModuleScope BenchKit { Resolve-BenchKitInterruptedRun })
        $lines[0] | Should -Match 'no-display-off-during-run Undone'
        Should -Invoke Undo-BenchKitTweak -ModuleName BenchKit -Times 1 -Exactly -ParameterFilter { $Scope -eq 'Run' }
    }

    It 'writes a recovered result that matches the schema' -Skip:($PSVersionTable.PSVersion.Major -lt 7) {
        Add-TestProgress -Stamp '20261212-004915' | Out-Null
        InModuleScope BenchKit { Resolve-BenchKitInterruptedRun } | Out-Null
        Get-Content -LiteralPath (Join-Path $root 'results/20261212-004915.json') -Raw | Test-Json -Schema $schemaText | Should -BeTrue
    }
}
