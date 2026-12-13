#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Background apps. Nothing real is scanned, closed or started: the process list, tray and
# startup lists, owners, counters, window messages, kills and launches are all mocked, and
# state/background.json goes to TestDrive.

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester block scoping')]
param()

BeforeAll {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $repoRoot 'src/BenchKit/BenchKit.psd1') -Force
    $sandbox = Join-Path $TestDrive 'root'
    New-Item -ItemType Directory -Path $sandbox | Out-Null
    Copy-Item -Path (Join-Path $repoRoot 'data') -Destination $sandbox -Recurse
    $storePath = Join-Path $sandbox 'state/background.json'

    $oneDrive = 'C:\Users\u\AppData\Local\Microsoft\OneDrive\OneDrive.exe'
    $steam = 'C:\Program Files (x86)\Steam\steam.exe'
    $gameBar = 'C:\Program Files\WindowsApps\Microsoft.XboxGamingOverlay_7.1_x64__8wekyb3d8bbwe\GameBar.exe'
    $hw = { param($x3d) [pscustomobject]@{ Id = 'c'; Name = 'c'; Hardware = [pscustomobject]@{ X3D = $x3d } } }
    $plainClass = & $hw 'none'
    $dualClass = & $hw 'dual'

    # CPU % = CPU time used / (5 s x logical processors).
    $n = [Environment]::ProcessorCount
    $pct = { param($p) [double]$p / 100 * 5e7 * $n }
    function Get-FakeProcess {
        param([int]$Id, [string]$Path, [int]$Session = 1, [int]$Parent = 1, [string]$CommandLine = '', [double]$Cpu = 0, [double]$RamMB = 50, [double]$Io = 0)
        [pscustomobject]@{ ProcessId = $Id; ParentProcessId = $Parent; Name = [IO.Path]::GetFileName($Path); Path = $Path; CommandLine = $CommandLine; SessionId = $Session; CpuTime = $Cpu; WorkingSet = $RamMB * 1MB; IoBytes = $Io }
    }
    # Each fake is (process, CPU % over the sample, extra I/O bytes over the sample).
    function Get-FakeSnapshot {
        param([switch]$After)
        $t = [datetime]'2026-12-13T10:00:00Z'
        $list = @(
            @{ P = (Get-FakeProcess -Id $PID -Path 'C:\Program Files\PowerShell\7\pwsh.exe' -Parent 999); C = 2 },
            @{ P = (Get-FakeProcess -Id 999 -Path 'C:\Apps\Term\Term.exe' -Parent 1) },
            @{ P = (Get-FakeProcess -Id 998 -Path 'C:\Apps\Term\Term.exe' -Parent 999 -RamMB 900); C = 9 },
            @{ P = (Get-FakeProcess -Id 100 -Path $oneDrive -CommandLine "`"$oneDrive`" /background" -RamMB 200); C = 8 },
            @{ P = (Get-FakeProcess -Id 101 -Path $steam -RamMB 400 -CommandLine "`"$steam`" -silent") },
            @{ P = (Get-FakeProcess -Id 102 -Path $steam -Parent 101 -RamMB 100); I = 20MB },
            @{ P = (Get-FakeProcess -Id 110 -Path (Join-Path $env:SystemRoot 'explorer.exe') -RamMB 300); C = 3 },
            @{ P = (Get-FakeProcess -Id 111 -Path 'C:\ProgramData\Microsoft\Windows Defender\Platform\4.18\MsMpEng.exe' -Session 0); C = 6 },
            @{ P = (Get-FakeProcess -Id 112 -Path 'C:\Program Files\AV\avthing.exe' -RamMB 500); C = 4 },
            @{ P = (Get-FakeProcess -Id 113 -Path 'C:\Program Files\Realtek\Audio\RtkAudUService64.exe'); C = 2 },
            @{ P = (Get-FakeProcess -Id 114 -Path $gameBar -RamMB 120); C = 2 },
            @{ P = (Get-FakeProcess -Id 115 -Path 'C:\Tools\idle.exe' -RamMB 20) },
            @{ P = (Get-FakeProcess -Id 116 -Path (Join-Path $sandbox 'tools\cinebench\Cinebench.exe') -RamMB 900); C = 50 },
            @{ P = (Get-FakeProcess -Id 117 -Path 'C:\Program Files\Vendor\svcagent.exe' -RamMB 600); C = 3 },
            @{ P = (Get-FakeProcess -Id 118 -Path 'C:\x\LibreHardwareMonitor.exe' -RamMB 300); C = 3 }
        )
        $procs = foreach ($e in $list) {
            $p = $e.P.PSObject.Copy()
            if ($After) {
                if ($e.C) { $p.CpuTime += & $pct $e.C }
                if ($e.I) { $p.IoBytes += $e.I }
            }
            $p
        }
        [pscustomobject]@{ Taken = $(if ($After) { $t.AddSeconds(5) } else { $t }); Processes = @($procs) }
    }
    $script:snapCalls = 0
}

AfterAll { Remove-Module BenchKit -ErrorAction SilentlyContinue }

Describe 'Background apps' {
    BeforeEach {
        $script:snapCalls = 0
        $script:running = @{}
        Remove-Item -LiteralPath $storePath -Force -ErrorAction SilentlyContinue
        Mock Get-BenchKitRoot -ModuleName BenchKit { Join-Path (Get-PSDrive TestDrive).Root 'root' }
        Mock Get-BenchKitProcessSnapshot -ModuleName BenchKit { $script:snapCalls++; Get-FakeSnapshot -After:($script:snapCalls % 2 -eq 0) }
        Mock Get-BenchKitGpuLoad -ModuleName BenchKit { @{ Available = $true; ByPid = @{ 100 = 0.5; 102 = 12.0 } } }
        Mock Get-BenchKitTrayPath -ModuleName BenchKit { @($oneDrive, 'C:\Program Files\Vendor\svcagent.exe', 'C:\Old\uninstalled.exe') }
        Mock Get-BenchKitStartupCommand -ModuleName BenchKit { @("`"$oneDrive`" /background", "`"$steam`" -silent") }
        Mock Get-BenchKitSecurityPath -ModuleName BenchKit { @('C:\Program Files\AV') }
        Mock Test-BenchKitProcessOwner -ModuleName BenchKit { $ProcessId -ne 117 }
        Mock Get-BenchKitAppDescription -ModuleName BenchKit { [IO.Path]::GetFileNameWithoutExtension($Path) }
        Mock Get-BenchKitBootTime -ModuleName BenchKit { '2026-12-13T08:00:00Z' }
        Mock Send-BenchKitCloseMessage -ModuleName BenchKit { 1 }
        Mock Wait-BenchKitProcessExit -ModuleName BenchKit { @() }
        Mock Start-BenchKitUserProcess -ModuleName BenchKit { }
        Mock Invoke-BenchKitKillTree -ModuleName BenchKit { }
        Mock Get-Process -ModuleName BenchKit -ParameterFilter { $Id } { [pscustomobject]@{ Id = $Id[0] } }
    }

    Context 'scan' {
        It 'lists Tray, Startup and loaded Other apps with their load, and nothing protected' {
            $apps = @(Get-BenchKitBackgroundApp -Class $plainClass -WarningAction SilentlyContinue)
            $apps.Id | Should -Be @('onedrive', 'steam', 'gamebar')
            $od = $apps | Where-Object Id -eq 'onedrive'
            $od.Source | Should -Be 'Tray, Startup'
            $od.Impact | Should -Be 'High'
            $od.CpuPct | Should -Be 8
            $od.GpuPct | Should -Be 0.5
            $od.ExitCommand | Should -Be '/shutdown'
            $od.CommandLine | Should -Match '/background$'
            $st = $apps | Where-Object Id -eq 'steam'
            $st.Source | Should -Be 'Startup'
            $st.Processes | Should -Be 2
            $st.RamMB | Should -Be 500
            $st.DiskMBps | Should -Be 4
            $st.GpuPct | Should -Be 12
            $st.Impact | Should -Be 'High'
            ($apps | Where-Object Id -eq 'gamebar').Source | Should -Be 'Other'
            ($apps | Where-Object Id -eq 'gamebar').Impact | Should -Be 'Medium'
        }

        It 'never lists Windows, security software, drivers, BenchKit tools, LibreHardwareMonitor, services or what hosts BenchKit' {
            $ids = @(Get-BenchKitBackgroundApp -Class $plainClass -WarningAction SilentlyContinue).Id
            foreach ($never in 'explorer', 'msmpeng', 'avthing', 'rtkaudservice64', 'rtkaudueservice64', 'cinebench', 'librehardwaremonitor', 'svcagent', 'pwsh', 'term', 'idle', 'uninstalled') { $ids | Should -Not -Contain $never }
        }

        It 'protects Xbox Game Bar on dual-CCD X3D CPUs (rule 7)' {
            @(Get-BenchKitBackgroundApp -Class $dualClass -WarningAction SilentlyContinue).Id | Should -Not -Contain 'gamebar'
        }

        It 'warns, read-only, when Windows itself is busy' {
            $null = Get-BenchKitBackgroundApp -Class $plainClass -WarningVariable w -WarningAction SilentlyContinue
            ($w -join "`n") | Should -Match 'Windows is busy: Microsoft Defender is scanning'
        }

        It 'leaves GPU blank when the counter is missing, and -NoSample skips the load' {
            Mock Get-BenchKitGpuLoad -ModuleName BenchKit { @{ Available = $false; ByPid = @{} } }
            (Get-BenchKitBackgroundApp -Class $plainClass -Id onedrive -WarningAction SilentlyContinue).GpuPct | Should -BeNullOrEmpty
            $quick = @(Get-BenchKitBackgroundApp -Class $plainClass -NoSample)
            $quick.Id | Should -Be @('onedrive', 'steam')
            $quick.Impact | Should -Be @('Unknown', 'Unknown')
            Should -Invoke Get-BenchKitGpuLoad -ModuleName BenchKit -Times 1 -Exactly
        }
    }

    Context 'close' {
        It '-WhatIf closes nothing and saves nothing' {
            $r = @(Stop-BenchKitBackgroundApp -Id onedrive -Class $plainClass -WhatIf)
            $r.Status | Should -Be 'WhatIf'
            $r.Message | Should -Match '/shutdown'
            Should -Invoke Start-BenchKitUserProcess -ModuleName BenchKit -Times 0
            Should -Invoke Send-BenchKitCloseMessage -ModuleName BenchKit -Times 0
            Test-Path -LiteralPath $storePath | Should -BeFalse
        }

        It 'saves path and command line before closing, then uses the polite exit command' {
            Mock Start-BenchKitUserProcess -ModuleName BenchKit {
                $saved = Get-Content -LiteralPath (Join-Path (Get-PSDrive TestDrive).Root 'root/state/background.json') -Raw | ConvertFrom-Json
                if ($saved.apps[0].commandLine -notmatch '/background') { throw 'not saved before closing' }
            }
            $r = Stop-BenchKitBackgroundApp -Id onedrive -Class $plainClass -Confirm:$false
            $r.Status | Should -Be 'Closed'
            Should -Invoke Start-BenchKitUserProcess -ModuleName BenchKit -Times 1 -Exactly -ParameterFilter { $FilePath -eq $oneDrive -and $Arguments -eq '/shutdown' }
            Should -Invoke Send-BenchKitCloseMessage -ModuleName BenchKit -Times 0
            $saved = Get-Content -LiteralPath $storePath -Raw | ConvertFrom-Json
            (Get-Content -LiteralPath $storePath -Raw) | Should -Match '"bootTime":\s*"2026-12-13T08:00:00Z"'
            $saved.apps[0].path | Should -Be $oneDrive
            $saved.apps[0].method | Should -Be 'polite'
        }

        It 'asks the windows to close when there is no exit command, and keeps no entry for an app that stays open' {
            Mock Wait-BenchKitProcessExit -ModuleName BenchKit { $ProcessId }
            $r = Stop-BenchKitBackgroundApp -Id steam -Class $plainClass -Confirm:$false
            $r.Status | Should -Be 'StillRunning'
            $r.Message | Should -Match 'Kill'
            Should -Invoke Send-BenchKitCloseMessage -ModuleName BenchKit -Times 1 -Exactly -ParameterFilter { @($ProcessId).Count -eq 2 }
            Test-Path -LiteralPath $storePath | Should -BeFalse
        }

        It 'refuses anything protected or not running' {
            $r = @(Stop-BenchKitBackgroundApp -Id explorer, avthing, cinebench, nope -Class $plainClass -Confirm:$false)
            @($r | Where-Object Status -ne 'NotListed') | Should -BeNullOrEmpty
            Should -Invoke Send-BenchKitCloseMessage -ModuleName BenchKit -Times 0
            Should -Invoke Invoke-BenchKitKillTree -ModuleName BenchKit -Times 0
            @(Stop-BenchKitBackgroundApp -Id gamebar -Class $dualClass -Confirm:$false).Status | Should -Be 'NotListed'
        }

        It 'kills only on -Kill, and -Force skips the second question' {
            $r = Stop-BenchKitBackgroundApp -Id steam -Kill -Force -Class $plainClass -Confirm:$false
            $r.Status | Should -Be 'Killed'
            Should -Invoke Invoke-BenchKitKillTree -ModuleName BenchKit -Times 2 -Exactly
            Should -Invoke Send-BenchKitCloseMessage -ModuleName BenchKit -Times 0
            (Get-Content -LiteralPath $storePath -Raw | ConvertFrom-Json).apps[0].method | Should -Be 'kill'
        }

        It 'takes apps from the pipeline' {
            $r = @(Get-BenchKitBackgroundApp -Class $plainClass -WarningAction SilentlyContinue | Where-Object Source -match 'Tray' | Stop-BenchKitBackgroundApp -Class $plainClass -Confirm:$false)
            $r.Id | Should -Be @('onedrive')
        }
    }

    Context 'restore' {
        BeforeEach {
            $entry = [pscustomobject]@{ id = 'onedrive'; name = 'OneDrive'; fileName = 'OneDrive.exe'; path = $oneDrive; commandLine = "`"$oneDrive`" /background"; closedAt = '2026-12-13T09:00:00Z'; method = 'polite' }
            InModuleScope BenchKit -Parameters @{ E = $entry } { param($E) Write-BenchKitBackgroundStore -Entries @($E) -Confirm:$false }
            $script:back = $false
            Mock Test-Path -ModuleName BenchKit -ParameterFilter { $PathType -eq 'Leaf' -and $LiteralPath -like '*OneDrive.exe' } { $true }
            Mock Test-BenchKitAppRunning -ModuleName BenchKit { $script:back }
            Mock Start-BenchKitUserProcess -ModuleName BenchKit { $script:back = $true }
        }

        It 'lists the closed apps from the file a crashed BenchKit left behind' {
            $c = @(Get-BenchKitBackgroundApp -Closed)
            $c.Id | Should -Be 'onedrive'
            $c.Running | Should -BeTrue -Because "the fake process list has OneDrive running again"
        }

        It 'restarts them as the normal user with the saved arguments and clears the list' {
            $r = Start-BenchKitBackgroundApp -Confirm:$false
            $r.Status | Should -Be 'Restarted'
            Should -Invoke Start-BenchKitUserProcess -ModuleName BenchKit -Times 1 -Exactly -ParameterFilter { $FilePath -eq $oneDrive -and $Arguments -eq '/background' }
            Test-Path -LiteralPath $storePath | Should -BeFalse
        }

        It '-WhatIf starts nothing and keeps the list' {
            (Start-BenchKitBackgroundApp -WhatIf).Status | Should -Be 'WhatIf'
            Should -Invoke Start-BenchKitUserProcess -ModuleName BenchKit -Times 0
            @(Get-BenchKitBackgroundApp -Closed).Count | Should -Be 1
        }

        It 'just drops an app that is already running, and reports one that does not come back' {
            $script:back = $true
            (Start-BenchKitBackgroundApp -Confirm:$false).Status | Should -Be 'AlreadyRunning'
            Should -Invoke Start-BenchKitUserProcess -ModuleName BenchKit -Times 0
            InModuleScope BenchKit -Parameters @{ E = $entry } { param($E) Write-BenchKitBackgroundStore -Entries @($E) -Confirm:$false }
            $script:back = $false
            Mock Start-BenchKitUserProcess -ModuleName BenchKit { }
            Mock Get-BenchKitBackgroundConfig -ModuleName BenchKit { [pscustomobject]@{ comeBackWaitSec = 1 } }
            $r = Start-BenchKitBackgroundApp -Confirm:$false
            $r.Status | Should -Be 'NotBack'
            $r.Message | Should -Match 'one-time flag'
        }

        It 'drops the list after a reboot: the apps came back with Windows' {
            Mock Get-BenchKitBootTime -ModuleName BenchKit { '2026-12-14T07:00:00Z' }
            @(Get-BenchKitBackgroundApp -Closed -WarningVariable w -WarningAction SilentlyContinue) | Should -BeNullOrEmpty
            ($w -join ' ') | Should -Match 'Windows restarted'
            Test-Path -LiteralPath $storePath | Should -BeFalse
        }
    }

    Context 'helpers' {
        It 'splits the arguments off a saved command line' {
            InModuleScope BenchKit {
                Get-BenchKitLaunchArgument -CommandLine '"C:\A B\app.exe" /background --x' -Path 'C:\A B\app.exe' | Should -Be '/background --x'
                Get-BenchKitLaunchArgument -CommandLine 'C:\A B\app.exe -silent' -Path 'C:\A B\app.exe' | Should -Be '-silent'
                Get-BenchKitLaunchArgument -CommandLine 'app.exe' -Path 'C:\x\app.exe' | Should -Be ''
                Get-BenchKitLaunchArgument -CommandLine $null -Path 'C:\x\app.exe' | Should -Be ''
            }
        }

        It 'turns known-folder tray paths into real paths' -Skip:($env:OS -ne 'Windows_NT') {
            InModuleScope BenchKit {
                Resolve-BenchKitKnownFolderPath -Path '{F38BF404-1D43-42F2-9305-67DE0B28FC23}\explorer.exe' | Should -Be (Join-Path $env:SystemRoot 'explorer.exe')
                Resolve-BenchKitKnownFolderPath -Path 'C:\Plain\app.exe' | Should -Be 'C:\Plain\app.exe'
                Resolve-BenchKitKnownFolderPath -Path '{00000000-0000-0000-0000-000000000000}\x.exe' | Should -BeNullOrEmpty
            }
        }

        It 'keeps only names, never paths, in the run block, and the report shows it' {
            InModuleScope BenchKit {
                Mock Get-BenchKitBackgroundConfig { [pscustomobject]@{ comeBackWaitSec = 0 } }
                Mock Measure-BenchKitBackground {
                    $app = [pscustomobject]@{ Id = 'onedrive'; Name = 'Microsoft OneDrive'; Path = 'C:\Users\u\OneDrive.exe'; Suggested = $true }
                    [pscustomobject]@{ Apps = $(if ($NoSample) { @() } else { @($app) }); Session = [pscustomobject]@{ cpuPct = 12.5; ramMB = 9000 }; Busy = @(); GpuAvailable = $true }
                }
                Mock Stop-BenchKitBackgroundApp { [pscustomobject]@{ Id = 'onedrive'; Name = 'Microsoft OneDrive'; Status = 'Closed'; Message = '' } }
                Mock Read-BenchKitBackgroundStore { [pscustomobject]@{ name = 'Microsoft OneDrive'; path = 'C:\Users\u\OneDrive.exe' } }
                Mock Start-Sleep { }
                $b = Close-BenchKitRunBackground -Class $null
                Should -Invoke Stop-BenchKitBackgroundApp -Times 1 -Exactly -ParameterFilter { $Id -contains 'onedrive' }
                $b.closed | Should -Be @('Microsoft OneDrive')
                $b.stillClosed | Should -Be @('Microsoft OneDrive')
                $b.loadBefore.cpuPct | Should -Be 12.5
                ($b | ConvertTo-Json -Depth 5) | Should -Not -Match 'OneDrive\.exe|\\\\'
                $html = ConvertTo-BenchKitHtml -Result ([pscustomobject]@{ status = 'Pass'; startedAt = 's'; endedAt = 'e'; benchkitVersion = '2'; notes = ''; recipe = [pscustomobject]@{ name = 'Quick' }; class = [pscustomobject]@{ id = 'c' }; steps = @(); background = $b })
                $html | Should -Match 'Background apps'
                $html | Should -Match '12.5% CPU, 9000 MB RAM'
            }
        }
    }
}
