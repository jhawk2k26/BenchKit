#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# The GUI is tested in two layers. Everything behind the buttons (jobs, tables, actions,
# the launcher) runs without a window, on any OS. The window itself is loaded, never
# shown, only on Windows in an STA session. No tool is installed, no tweak applied and
# no recipe run: actions are mocked or use -WhatIf previews.

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester block scoping')]
param()

BeforeDiscovery {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $manifest = Join-Path $repoRoot 'src/BenchKit/BenchKit.psd1'
    $exported = @((Import-PowerShellDataFile -LiteralPath $manifest).FunctionsToExport | Where-Object { $_ -ne 'Show-BenchKitGui' } | ForEach-Object { @{ Function = $_ } })
    $canShowWpf = ($env:OS -eq 'Windows_NT') -and ([Threading.Thread]::CurrentThread.GetApartmentState() -eq [Threading.ApartmentState]::STA)
}

BeforeAll {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $repoRoot 'src/BenchKit/BenchKit.psd1') -Force
    # Reports would download the public baselines; tests never reach the network (tests/Typical.Tests.ps1 covers it).
    Mock Get-BenchKitReportBaseline -ModuleName BenchKit { @() }
    $savedBaselinesUrl = $env:BENCHKIT_BASELINES_URL
    $env:BENCHKIT_BASELINES_URL = 'file:///benchkit-tests-no-baselines.json'
    $xamlPath = Join-Path $repoRoot 'src/BenchKit/Gui/MainWindow.xaml'
    $xamlText = Get-Content -LiteralPath $xamlPath -Raw
    $launcher = Join-Path $repoRoot 'BenchKit.ps1'
    $fakeClass = [pscustomobject]@{ Id = 'generic-safe'; Name = 'plain'; Notes = ''; Hardware = [pscustomobject]@{ CpuName = 'Test CPU'; GpuName = 'Test GPU'; FormFactor = 'desktop' }; Profile = [pscustomobject]@{ recipeOverrides = $null; tweaks = @() } }

    function Add-TestResult {
        param([string]$Stamp, [double]$Score, [string]$Notes = '')
        [pscustomobject]@{
            schemaVersion = 1; benchkitVersion = '2.0.0'; startedAt = '2026-12-10T20:00:00.0000000Z'; endedAt = '2026-12-10T20:10:00.0000000Z'; status = 'Pass'; reasons = @()
            recipe = [pscustomobject]@{ id = 'quick'; name = 'Quick'; overridden = $false }; class = [pscustomobject]@{ id = 'generic-safe'; name = 'plain' }
            hardware = [pscustomobject]@{ CpuName = 'Test CPU'; GpuName = 'Test GPU' }
            steps = @([pscustomobject]@{ id = 'cb-multi'; name = 'Cinebench'; kind = 'cinebench'; tool = 'cinebench'; settings = [pscustomobject]@{ test = 'multi' }; status = 'Pass'; score = [pscustomobject]@{ value = $Score; unit = 'pts'; higherIsBetter = $true }; exitCode = 0; durationSec = 60; message = '' })
            sensors = [pscustomobject]@{ source = 'none'; samples = 0; peakCpuTempC = 80; peakGpuTempC = 50; minPerfLimitPct = $null; warnings = @() }
            whea = [pscustomobject]@{ readable = $true; count = 0; events = @() }
            tweaks = @(); notes = $Notes
        } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $resultsDir "$Stamp.json") -Encoding UTF8
        Join-Path $resultsDir "$Stamp.json"
    }
}

AfterAll {
    $env:BENCHKIT_BASELINES_URL = $savedBaselinesUrl
    Remove-Module BenchKit -ErrorAction SilentlyContinue
}

Describe 'GUI window definition' {
    It 'is well-formed XAML with no code-behind hooks' {
        { [xml]$xamlText } | Should -Not -Throw
        $xamlText | Should -Not -Match 'x:Class='
        $xamlText | Should -Not -Match '\s(Click|Checked|SelectionChanged|Loaded)="'
    }

    It 'has the six tabs the plan names' {
        foreach ($tab in 'TabTools', 'TabTweaks', 'TabBackground', 'TabRun', 'TabReport', 'TabShare') { $xamlText | Should -Match "x:Name=`"$tab`"" }
    }

    It 'has a Share tab that shows the JSON read-only and a share offer on the Run tab that starts hidden' {
        $xamlText | Should -Match 'x:Name="ShareJson"[^>]*IsReadOnly="True"'
        $xamlText | Should -Match 'x:Name="SharePromptPanel"[^>]*Visibility="Collapsed"'
        InModuleScope BenchKit { Get-BenchKitGuiClickName | Should -Contain 'ShareButton' }
    }
}

Describe 'CLI parity' {
    It 'drives <Function> from at least one control that exists' -ForEach $exported {
        $names = InModuleScope BenchKit -Parameters @{ Xaml = $xamlText } { param($Xaml) Get-BenchKitGuiControlName -Xaml $Xaml }
        $map = InModuleScope BenchKit { Get-BenchKitGuiParity }
        $map.Contains($Function) | Should -BeTrue -Because "$Function needs a GUI control"
        foreach ($control in $map[$Function]) { $names | Should -Contain $control }
    }

    It 'wires every clickable control to a real action' {
        InModuleScope BenchKit -Parameters @{ Xaml = $xamlText } {
            param($Xaml)
            Mock Invoke-BenchKitGuiRefresh { }
            Mock Invoke-BenchKitGuiInstall { }
            Mock Invoke-BenchKitGuiTweak { }
            Mock Invoke-BenchKitGuiUndo { }
            Mock Invoke-BenchKitGuiRestorePoint { }
            Mock Invoke-BenchKitGuiRun { }
            Mock Invoke-BenchKitGuiReport { }
            Mock Invoke-BenchKitGuiElevate { }
            Mock Invoke-BenchKitGuiBackground { }
            Mock Invoke-BenchKitGuiShare { }
            Mock Save-BenchKitGuiSetting { }
            Initialize-BenchKitGuiState
            $names = Get-BenchKitGuiControlName -Xaml $Xaml
            foreach ($name in @(Get-BenchKitGuiClickName) + 'TweaksScope', 'RunRecipe', 'ReportGrid', 'Loaded', 'Tick') {
                if ($name -notin 'Loaded', 'Tick') { $names | Should -Contain $name }
                Invoke-BenchKitGuiCommand -Name $name
                ($script:BenchKitGui.Log -join "`n") | Should -Not -Match 'No action is wired|ERROR' -Because "$name should have an action"
            }
            Invoke-BenchKitGuiCommand -Name 'Nope'
            $script:BenchKitGui.Log[-1] | Should -Match 'No action is wired'
        }
    }
}

Describe 'BenchKit.ps1 launcher' {
    BeforeAll { $help = @(& $launcher help) }

    It 'has a command for <Function>' -ForEach $exported {
        $help.Function | Should -Contain $Function
    }

    It 'opens the GUI by default and lists it in help' {
        ($help | Where-Object Command -eq 'gui').Function | Should -Be 'Show-BenchKitGui'
        (Get-Content -LiteralPath $launcher -Raw) | Should -Match "\`$Command = 'gui'"
    }

    It 'passes named parameters through to the function' {
        $r = & $launcher recipes -Id quick -Class $fakeClass
        @($r).Count | Should -Be 1
        $r.Id | Should -Be 'quick'
        (& $launcher Get-BenchKitRecipe -Id standard -Class $fakeClass).Id | Should -Be 'standard'
    }

    It 'rejects an unknown command' {
        { & $launcher frobnicate } | Should -Throw '*Unknown command*'
    }

    It 'BenchKit.cmd runs a command in Windows PowerShell, whatever shell started it' -Skip:($env:OS -ne 'Windows_NT') {
        # Started from pwsh 7, cmd.exe hands Windows PowerShell a PSModulePath it cannot use unless the .cmd clears it.
        # Redirection is done by cmd.exe: Windows PowerShell turns native stderr into errors.
        Push-Location -LiteralPath $repoRoot
        try {
            $out = & $env:ComSpec /c '.\BenchKit.cmd info 2>&1' | Out-String
            $LASTEXITCODE | Should -Be 0 -Because $out
            $out | Should -Match 'PowerShellEdition\s*:\s*Desktop'
            $null = & $env:ComSpec /c '.\BenchKit.cmd frobnicate >nul 2>&1'
            $LASTEXITCODE | Should -Not -Be 0
        }
        finally { Pop-Location }
    }
}

Describe 'GUI background jobs' {
    BeforeEach { InModuleScope BenchKit { Initialize-BenchKitGuiState } }
    AfterEach { InModuleScope BenchKit { if ($script:BenchKitGui.Job) { Request-BenchKitGuiJobStop; Wait-BenchKitGuiJob }; $script:BenchKitGui = $null } }

    It 'collects output, warnings and errors, and hands the arguments to OnDone' {
        InModuleScope BenchKit {
            $script:seen = $null
            $started = Invoke-BenchKitGuiJob -Name 'demo' -Script 'param($A) Write-Warning "careful $A"; Write-Error "bad"; "out1"; "out2"' -Arguments @{ A = 5 } -OnDone {
                param($Results, $Context, $Failure)
                $script:seen = @{ Results = $Results; A = $Context.A; Failure = $Failure }
            }
            $started | Should -BeTrue
            Wait-BenchKitGuiJob
            $script:seen.Results | Should -Be @('out1', 'out2')
            $script:seen.A | Should -Be 5
            $script:seen.Failure | Should -BeNullOrEmpty
            $log = $script:BenchKitGui.Log -join "`n"
            $log | Should -Match 'WARNING: careful 5'
            $log | Should -Match 'ERROR: bad'
            $script:BenchKitGui.Job | Should -BeNullOrEmpty
        }
    }

    It 'runs the job with the module loaded and reports a terminating error as the failure' {
        InModuleScope BenchKit {
            $script:seen = $null
            [void](Invoke-BenchKitGuiJob -Name 'boom' -Script '(Get-BenchKitInfo).Version; throw "kaput"' -OnDone { $script:seen = @{ Results = $args[0]; Failure = $args[2] } })
            Wait-BenchKitGuiJob
            $script:seen.Results | Should -Be (Get-BenchKitInfo).Version
            $script:seen.Failure | Should -Be 'kaput'
        }
    }

    It 'allows one job at a time' {
        InModuleScope BenchKit {
            Invoke-BenchKitGuiJob -Name 'slow' -Script 'Start-Sleep -Seconds 20' | Should -BeTrue
            Invoke-BenchKitGuiJob -Name 'second' -Script '1' | Should -BeFalse
            $script:BenchKitGui.Log[-1] | Should -Match 'Busy'
        }
    }

    It 'stops a job like Ctrl+C: its finally block still runs' {
        $flag = Join-Path $TestDrive 'cleaned.txt'
        InModuleScope BenchKit -Parameters @{ Flag = $flag } {
            param($Flag)
            $script:seen = $null
            [void](Invoke-BenchKitGuiJob -Name 'sleepy' -Script 'param($Flag) try { Start-Sleep -Seconds 60 } finally { Set-Content -LiteralPath $Flag -Value cleaned }' -Arguments @{ Flag = $Flag } -OnDone { $script:seen = $args[2] })
            Start-Sleep -Milliseconds 800
            Request-BenchKitGuiJobStop
            Wait-BenchKitGuiJob -TimeoutSec 30
            $script:seen | Should -Be 'Stopped.'
        }
        Get-Content -LiteralPath $flag | Should -Be 'cleaned'
    }

    It 'previews a run through the real Invoke-BenchKitRun -WhatIf and starts nothing' {
        InModuleScope BenchKit -Parameters @{ Class = $fakeClass } {
            param($Class)
            Mock Show-BenchKitGuiConfirm { throw 'A preview must not ask.' }
            $script:BenchKitGui.Class = $Class
            $script:BenchKitGui.Recipes = @(Get-BenchKitRecipe -Class $Class)
            Invoke-BenchKitGuiRun -Preview
            Wait-BenchKitGuiJob -TimeoutSec 120
            $log = $script:BenchKitGui.Log -join "`n"
            $log | Should -Match 'Preview run quick: done'
            $log | Should -Match 'Idle baseline: WhatIf'
            $log | Should -Not -Match 'Run status'
        }
    }
}

Describe 'GUI tables' {
    BeforeEach { InModuleScope BenchKit { Initialize-BenchKitGuiState } }
    AfterEach { InModuleScope BenchKit { $script:BenchKitGui = $null } }

    It 'pre-checks tools that are recommended, missing and installable, then keeps the user''s checks' {
        InModuleScope BenchKit {
            $tool = { param($id, $rec, $inst, $src) [pscustomobject]@{ Kind = 'Tool'; Value = [pscustomobject]@{ Id = $id; Name = $id; Category = 'c'; Source = $src; Recommended = $rec; Automatable = $false; License = 'l'; Installed = $inst } } }
            Import-BenchKitGuiData -Kind Tools -Item @((& $tool 'a' $true $false 'winget'), (& $tool 'b' $true $true 'winget'), (& $tool 'c' $false $false 'winget'), (& $tool 'd' $true $false 'detect'))
            Get-BenchKitGuiChecked -Table Tools | Should -Be @('a')
            Invoke-BenchKitGuiCommand -Name 'ToolsSelectNone'
            Get-BenchKitGuiChecked -Table Tools | Should -BeNullOrEmpty
            foreach ($v in $script:BenchKitGui.Tables.Tools.DefaultView) { if ($v['Id'] -in 'a', 'c') { $v['Selected'] = $true } }
            # 'a' gets installed, 'c' does not: a loses its check, c keeps it.
            Import-BenchKitGuiData -Kind Tools -Item @((& $tool 'a' $true $true 'winget'), (& $tool 'c' $false $false 'winget'))
            Get-BenchKitGuiChecked -Table Tools | Should -Be @('c')
            Invoke-BenchKitGuiCommand -Name 'ToolsSelectRecommended'
            Get-BenchKitGuiChecked -Table Tools | Should -BeNullOrEmpty
        }
    }

    It 'shows the class, recipes and steps from a refresh' {
        InModuleScope BenchKit -Parameters @{ Class = $fakeClass } {
            param($Class)
            $items = @([pscustomobject]@{ Kind = 'Class'; Value = $Class }) + @(Get-BenchKitRecipe -Class $Class | ForEach-Object { [pscustomobject]@{ Kind = 'Recipe'; Value = $_ } })
            Import-BenchKitGuiData -Kind Recipes -Item $items
            $script:BenchKitGui.Class.Id | Should -Be 'generic-safe'
            (Get-BenchKitGuiRecipe).Id | Should -Be 'quick'
            $script:BenchKitGui.Tables.Steps.Rows.Count | Should -Be @((Get-BenchKitRecipe -Id quick -Class $Class).Steps).Count
            $script:BenchKitGui.Tables.Steps.Rows[0].Id | Should -Be 'idle'
        }
    }

    It 'lists results with scores, and reads startedAt as text or as a date' {
        InModuleScope BenchKit {
            $r = [pscustomobject]@{ ResultPath = 'C:\r\20261210-200000.json'; startedAt = '2026-12-10T20:00:00.0000000Z'; status = 'Pass'; notes = 'stock'
                recipe = [pscustomobject]@{ id = 'quick' }; sensors = [pscustomobject]@{ peakCpuTempC = 81.5; peakGpuTempC = $null }
                steps = @([pscustomobject]@{ id = 'idle'; score = $null }, [pscustomobject]@{ id = 'cb-multi'; score = [pscustomobject]@{ value = 2345.67; unit = 'pts' } })
            }
            Import-BenchKitGuiData -Kind Results -Item @([pscustomobject]@{ Kind = 'Result'; Value = $r })
            $row = $script:BenchKitGui.Tables.Results.Rows[0]
            $row.Status | Should -Be 'Pass'
            $row.Scores | Should -Match '^cb-multi 2345[.,]67 pts$'
            $row.PeakGpu | Should -Be ''
            $expected = ([datetime]'2026-12-10T20:00:00Z').ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss')
            $row.Started | Should -Be $expected
            ConvertTo-BenchKitGuiLocalTime ([datetime]::SpecifyKind([datetime]'2026-12-10T20:00:00', 'Utc')) | Should -Be $expected
            Import-BenchKitGuiData -Kind Results -Item @()
            $script:BenchKitGui.Tables.Results.Rows.Count | Should -Be 0
        }
    }
}

Describe 'GUI actions' {
    BeforeEach {
        InModuleScope BenchKit {
            Initialize-BenchKitGuiState
            Mock Invoke-BenchKitGuiJob { $true }
            $row = { param($id, $status, $pending) @{ Selected = $true; Id = $id; Name = "name-$id"; Scope = 'persistent'; Status = $status; Current = 'old'; Target = 'new'; Pending = $pending; Description = '' } }
            Add-BenchKitGuiRow -Table Tweaks -Value (& $row 'todo' 'NotApplied' '')
            Add-BenchKitGuiRow -Table Tweaks -Value (& $row 'set' 'Applied' 'Yes')
            Add-BenchKitGuiRow -Table Tools -Value @{ Selected = $true; Id = 'cpuz'; Name = 'CPU-Z'; Source = 'winget'; Installed = 'No' }
        }
    }
    AfterEach { InModuleScope BenchKit { $script:BenchKitGui = $null } }

    It 'asks before installing, and installs nothing when the answer is no' {
        InModuleScope BenchKit {
            Mock Show-BenchKitGuiConfirm { $false }
            Invoke-BenchKitGuiInstall
            Should -Invoke Show-BenchKitGuiConfirm -Times 1 -Exactly
            Should -Invoke Invoke-BenchKitGuiJob -Times 0 -Exactly
        }
    }

    It 'previews an install without asking, as Install-BenchKitTool -WhatIf' {
        InModuleScope BenchKit {
            Mock Show-BenchKitGuiConfirm { throw 'A preview must not ask.' }
            Invoke-BenchKitGuiInstall -Preview
            Should -Invoke Invoke-BenchKitGuiJob -Times 1 -Exactly -ParameterFilter { $Arguments.Preview -eq $true -and $Arguments.Id -contains 'cpuz' -and $Script -match 'Install-BenchKitTool .*-WhatIf:\$Preview' }
        }
    }

    It 'refuses to apply tweaks when not elevated' {
        InModuleScope BenchKit {
            Mock Show-BenchKitGuiConfirm { $true }
            $script:BenchKitGui.IsAdmin = $false
            Invoke-BenchKitGuiTweak
            Should -Invoke Invoke-BenchKitGuiJob -Times 0 -Exactly
            $script:BenchKitGui.Log[-1] | Should -Match 'administrator'
        }
    }

    It 'lists exactly the tweaks that will change before applying them' {
        InModuleScope BenchKit {
            Mock Show-BenchKitGuiConfirm { $true }
            $script:BenchKitGui.IsAdmin = $true
            Invoke-BenchKitGuiTweak
            Should -Invoke Show-BenchKitGuiConfirm -Times 1 -Exactly -ParameterFilter { $Message -match 'restore point' -and $Message -match 'name-todo: old -> new' -and $Message -notmatch 'name-set' }
            Should -Invoke Invoke-BenchKitGuiJob -Times 1 -Exactly -ParameterFilter { $Arguments.Preview -eq $false -and $Script -match 'Invoke-BenchKitTweak' }
        }
    }

    It 'undoes only checked tweaks that have a saved state' {
        InModuleScope BenchKit {
            Mock Show-BenchKitGuiConfirm { $true }
            Invoke-BenchKitGuiUndo
            Should -Invoke Invoke-BenchKitGuiJob -Times 1 -Exactly -ParameterFilter { @($Arguments.Id).Count -eq 1 -and $Arguments.Id[0] -eq 'set' }
        }
    }

    It 'does not start a run without a yes, and passes the tab settings when it does' {
        InModuleScope BenchKit -Parameters @{ Class = $fakeClass } {
            param($Class)
            $script:BenchKitGui.Class = $Class
            $script:BenchKitGui.Recipes = @(Get-BenchKitRecipe -Class $Class)
            $script:BenchKitGui.Controls['RunNotes'] = [pscustomobject]@{ Text = 'stock settings' }
            $script:BenchKitGui.Controls['RunNoTweaks'] = [pscustomobject]@{ IsChecked = $true }
            Mock Show-BenchKitGuiConfirm { $false }
            Invoke-BenchKitGuiRun
            Should -Invoke Invoke-BenchKitGuiJob -Times 0 -Exactly
            Mock Show-BenchKitGuiConfirm { $true }
            Invoke-BenchKitGuiRun
            Should -Invoke Invoke-BenchKitGuiJob -Times 1 -Exactly -ParameterFilter { $Arguments.Recipe -eq 'quick' -and $Arguments.Notes -eq 'stock settings' -and $Arguments.NoTweaks -eq $true -and $Arguments.Preview -eq $false }
        }
    }
}

Describe 'GUI report actions' {
    BeforeEach {
        # Mock bodies cannot rely on test variables, so the folder is derived from TestDrive.
        $resultsDir = Join-Path (Get-PSDrive TestDrive).Root 'gui-results'
        if (Test-Path -LiteralPath $resultsDir) { Remove-Item -LiteralPath $resultsDir -Recurse -Force }
        New-Item -ItemType Directory -Path $resultsDir | Out-Null
        Mock Get-BenchKitResultsPath -ModuleName BenchKit { Join-Path (Get-PSDrive TestDrive).Root 'gui-results' }
        $older = Add-TestResult -Stamp '20261210-200000' -Score 2000 -Notes 'before'
        $newer = Add-TestResult -Stamp '20261212-101500' -Score 2200
        InModuleScope BenchKit { Initialize-BenchKitGuiState }
    }
    AfterEach { InModuleScope BenchKit { $script:BenchKitGui = $null } }

    It 'compares two runs with the older one as the reference' {
        InModuleScope BenchKit -Parameters @{ Paths = @($newer, $older) } {
            param($Paths)
            Invoke-BenchKitGuiReport -Action Compare -Path $Paths
            $row = $script:BenchKitGui.Tables.Compare.Rows | Where-Object { $_.Metric -eq 'cb-multi' }
            $row.Reference | Should -Be '2000'
            $row.Difference | Should -Be '2200'
            $row.Verdict | Should -Be 'Better'
            $script:BenchKitGui.Controls['ReportSwap'] = [pscustomobject]@{ IsChecked = $true }
            Invoke-BenchKitGuiReport -Action Compare -Path $Paths
            ($script:BenchKitGui.Tables.Compare.Rows | Where-Object { $_.Metric -eq 'cb-multi' }).Verdict | Should -Be 'Worse'
        }
    }

    It 'needs exactly two runs to compare and a sane tolerance' {
        InModuleScope BenchKit -Parameters @{ Paths = @($newer, $older) } {
            param($Paths)
            Invoke-BenchKitGuiReport -Action Compare -Path $Paths[0]
            $script:BenchKitGui.Log[-1] | Should -Match 'Select 2 run'
            $script:BenchKitGui.Controls['ReportTolerance'] = [pscustomobject]@{ Text = 'lots' }
            Invoke-BenchKitGuiReport -Action Compare -Path $Paths
            $script:BenchKitGui.Log[-1] | Should -Match 'tolerance'
            $script:BenchKitGui.Tables.Compare.Rows.Count | Should -Be 0
        }
    }

    It 'saves notes, rewrites the report and reloads the list' {
        InModuleScope BenchKit -Parameters @{ Path = $older } {
            param($Path)
            $script:BenchKitGui.Controls['ReportNotes'] = [pscustomobject]@{ Text = 'after repaste' }
            $script:BenchKitGui.Controls['ReportAppendNote'] = [pscustomobject]@{ IsChecked = $true }
            Invoke-BenchKitGuiReport -Action Note -Path $Path
            (Get-BenchKitResult -Path $Path).notes | Should -Match 'before\r?\nafter repaste'
            Test-Path -LiteralPath ([IO.Path]::ChangeExtension($Path, '.html')) | Should -BeTrue
            $script:BenchKitGui.Tables.Results.Rows.Count | Should -Be 2
        }
    }

    It 'writes a report to the path picked in the save dialog' {
        $target = Join-Path (Get-PSDrive TestDrive).Root 'picked.html'
        InModuleScope BenchKit -Parameters @{ Path = $newer } {
            param($Path)
            Mock Read-BenchKitGuiSavePath { Join-Path (Get-PSDrive TestDrive).Root 'picked.html' }
            Invoke-BenchKitGuiReport -Action SaveAs -Path $Path
        }
        (Get-Content -LiteralPath $target -Raw) | Should -Match '<html'
    }
}

Describe 'GUI elevation' -Skip:($env:OS -ne 'Windows_NT') {
    BeforeEach {
        Mock Test-BenchKitAdmin -ModuleName BenchKit { $false }
        Mock Start-Process -ModuleName BenchKit { }
        # Never open a window here: the marker proves Show-BenchKitGui got past elevation.
        Mock Initialize-BenchKitGuiWindow -ModuleName BenchKit { throw 'window opened' }
    }

    It 'asks for admin once and leaves the opening to the elevated window' {
        { Show-BenchKitGui } | Should -Not -Throw
        Should -Invoke Start-Process -ModuleName BenchKit -Times 1 -Exactly -ParameterFilter { $Verb -eq 'RunAs' -and $FilePath -match 'WindowsPowerShell\\v1\.0\\powershell\.exe$' -and $ArgumentList[-1] -eq 'gui' -and ($ArgumentList -join ' ') -match 'BenchKit\.ps1' }
        Should -Invoke Initialize-BenchKitGuiWindow -ModuleName BenchKit -Times 0 -Exactly
    }

    It 'opens unelevated when UAC is declined' {
        Mock Start-Process -ModuleName BenchKit { throw 'The operation was canceled by the user.' }
        { Show-BenchKitGui -WarningAction SilentlyContinue } | Should -Throw 'window opened'
    }

    It 'does not ask when already elevated or with -NoElevate' {
        { Show-BenchKitGui -NoElevate } | Should -Throw 'window opened'
        Mock Test-BenchKitAdmin -ModuleName BenchKit { $true }
        { Show-BenchKitGui } | Should -Throw 'window opened'
        Should -Invoke Start-Process -ModuleName BenchKit -Times 0 -Exactly
    }
}

Describe 'GUI theme' {
    BeforeAll {
        # A real file system path: TestDrive:\ paths did not round-trip on the Windows runner.
        $settingsFile = Join-Path $TestDrive 'gui.json'
        Mock Get-BenchKitGuiSettingPath -ModuleName BenchKit { $settingsFile }
    }
    AfterEach { Remove-Item -LiteralPath $settingsFile -ErrorAction SilentlyContinue }

    It 'has a dark and a light palette with exactly the brushes the window uses' {
        InModuleScope BenchKit -Parameters @{ Xaml = $xamlText } {
            param($Xaml)
            $dark = Get-BenchKitGuiPalette -Name Dark
            $light = Get-BenchKitGuiPalette -Name Light
            @($light.Keys) | Should -Be @($dark.Keys)
            $used = @([regex]::Matches($Xaml, '\{DynamicResource (\w+)\}') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
            foreach ($key in $used) { $dark.Contains($key) | Should -BeTrue -Because "$key is used in the XAML" }
            # The XAML's built-in brushes are the dark ones, so the window is dark even before the theme code runs.
            foreach ($key in $dark.Keys) { $Xaml | Should -Match ('x:Key="{0}" Color="{1}"' -f $key, $dark[$key]) }
        }
    }

    It 'keeps template parts out of the window''s control names' {
        InModuleScope BenchKit -Parameters @{ Xaml = $xamlText } {
            param($Xaml)
            $names = Get-BenchKitGuiControlName -Xaml $Xaml
            $names | Should -Contain 'ThemeLight'
            $names | Should -Not -Contain 'PART_Track'
            $names | Should -Not -Contain 'Bd'
        }
    }

    It 'is dark by default, reads a saved light theme and ignores a broken file' {
        InModuleScope BenchKit -Parameters @{ File = $settingsFile } {
            param($File)
            Get-BenchKitGuiSettingPath | Should -Be $File
            (Get-BenchKitGuiSetting).Theme | Should -Be 'Dark'
            Save-BenchKitGuiSetting -Theme Light
            Get-Content -LiteralPath $File -Raw | Should -Match '"theme":\s*"Light"'
            (Get-BenchKitGuiSetting).Theme | Should -Be 'Light'
            Set-Content -LiteralPath $File -Value '{ not json'
            (Get-BenchKitGuiSetting).Theme | Should -Be 'Dark'
            Set-Content -LiteralPath $File -Value '{ "theme": "purple" }'
            (Get-BenchKitGuiSetting).Theme | Should -Be 'Dark'
        }
    }

    It 'flips the theme from the toggle and remembers it' {
        InModuleScope BenchKit {
            Initialize-BenchKitGuiState
            $script:BenchKitGui.Theme | Should -Be 'Dark'
            Invoke-BenchKitGuiCommand -Name 'ThemeLight'
            $script:BenchKitGui.Theme | Should -Be 'Light'
            (Get-BenchKitGuiSetting).Theme | Should -Be 'Light'
            Invoke-BenchKitGuiCommand -Name 'ThemeLight'
            (Get-BenchKitGuiSetting).Theme | Should -Be 'Dark'
            ($script:BenchKitGui.Log -join "`n") | Should -Not -Match 'ERROR'
        }
    }
}

Describe 'GUI window (Windows, STA)' -Skip:(-not $canShowWpf) {
    BeforeAll {
        # Built once, never shown. The first refresh is not started (no Loaded event).
        # The theme setting goes to TestDrive, never to the real state folder.
        $settingsFile = Join-Path $TestDrive 'gui.json'
        Mock Get-BenchKitGuiSettingPath -ModuleName BenchKit { $settingsFile }
        InModuleScope BenchKit { Initialize-BenchKitGuiWindow }
    }
    AfterAll {
        InModuleScope BenchKit {
            if ($script:BenchKitGui) {
                if ($script:BenchKitGui.Timer) { $script:BenchKitGui.Timer.Stop() }
                if ($script:BenchKitGui.Window) { $script:BenchKitGui.Window.Close() }
            }
            $script:BenchKitGui = $null
        }
    }

    It 'loads the XAML and finds every named control' {
        InModuleScope BenchKit -Parameters @{ Xaml = $xamlText } {
            param($Xaml)
            $script:BenchKitGui.Window.GetType().FullName | Should -Be 'System.Windows.Window'
            foreach ($name in (Get-BenchKitGuiControlName -Xaml $Xaml)) { $script:BenchKitGui.Controls.ContainsKey($name) | Should -BeTrue -Because "$name should be found in the window" }
        }
    }

    It 'binds the grids to the tables and fills the header' {
        InModuleScope BenchKit {
            $c = $script:BenchKitGui.Controls
            Add-BenchKitGuiRow -Table Tools -Value @{ Selected = $true; Id = 'cpuz'; Name = 'CPU-Z'; Recommended = 'Yes'; Installed = 'No'; Source = 'winget' }
            $c.ToolsGrid.Items.Count | Should -Be 1
            $c.InfoText.Text | Should -Match '^BenchKit \d'
            $c.AdminText.Text | Should -Not -BeNullOrEmpty
            $c.ShareJson.IsReadOnly | Should -BeTrue
            $c.SharePromptPanel.Visibility | Should -Be 'Collapsed'
            $c.StopButton.IsEnabled | Should -BeFalse
            $c.AfterRunPanel.Visibility | Should -Be 'Collapsed'
            Import-BenchKitGuiBackground -Kind Apps -Item @([pscustomobject]@{ Id = 'a'; Name = 'A'; Impact = 'High'; Source = 'Tray'; CpuPct = 9; RamMB = 1; DiskMBps = 0; GpuPct = $null; Processes = 1; Note = ''; Suggested = $true })
            $c.BackgroundGrid.Items.Count | Should -Be 1
        }
    }

    It 'routes a real button click to its action' {
        InModuleScope BenchKit {
            $c = $script:BenchKitGui.Controls
            Get-BenchKitGuiChecked -Table Tools | Should -Be @('cpuz')
            $click = New-Object -TypeName Windows.RoutedEventArgs -ArgumentList ([Windows.Controls.Primitives.ButtonBase]::ClickEvent)
            $c.ToolsSelectNone.RaiseEvent($click)
            Get-BenchKitGuiChecked -Table Tools | Should -BeNullOrEmpty
            $c.ToolsSelectRecommended.RaiseEvent($click)
            Get-BenchKitGuiChecked -Table Tools | Should -Be @('cpuz')
        }
    }

    It 'fills the recipe picker and shows the steps of the picked recipe' {
        InModuleScope BenchKit -Parameters @{ Class = $fakeClass } {
            param($Class)
            Import-BenchKitGuiData -Kind Recipes -Item @(Get-BenchKitRecipe -Class $Class | ForEach-Object { [pscustomobject]@{ Kind = 'Recipe'; Value = $_ } })
            $c = $script:BenchKitGui.Controls
            $c.RunRecipe.Items.Count | Should -Be 5
            $c.RunRecipe.SelectedIndex = 1
            (Get-BenchKitGuiRecipe).Id | Should -Be 'standard'
            $c.RunSteps.Items.Count | Should -Be @((Get-BenchKitRecipe -Id standard -Class $Class).Steps).Count
            $c.RunRecipeText.Text | Should -Not -BeNullOrEmpty
        }
    }

    It 'opens dark and repaints light from the Light mode check box' {
        InModuleScope BenchKit {
            $gui = $script:BenchKitGui
            $c = $gui.Controls
            $c.ThemeLight.IsChecked | Should -BeFalse
            $gui.Window.Resources['BkBg'].Color.ToString() | Should -Be '#FF1E1F22'
            $click = New-Object -TypeName Windows.RoutedEventArgs -ArgumentList ([Windows.Controls.Primitives.ButtonBase]::ClickEvent)
            $c.ThemeLight.IsChecked = $true
            $c.ThemeLight.RaiseEvent($click)
            $gui.Window.Resources['BkBg'].Color.ToString() | Should -Be '#FFF3F3F3'
            (Get-BenchKitGuiSetting).Theme | Should -Be 'Light'
            $c.ThemeLight.IsChecked = $false
            $c.ThemeLight.RaiseEvent($click)
            $gui.Window.Resources['BkBg'].Color.ToString() | Should -Be '#FF1E1F22'
            (Get-BenchKitGuiSetting).Theme | Should -Be 'Dark'
        }
    }

    It 'turns the buttons off while a job runs and back on after' {
        InModuleScope BenchKit {
            $c = $script:BenchKitGui.Controls
            [void](Invoke-BenchKitGuiJob -Name 'tiny' -Script 'Start-Sleep -Milliseconds 300; 1')
            $c.RunStart.IsEnabled | Should -BeFalse
            $c.StopButton.IsEnabled | Should -BeTrue
            Wait-BenchKitGuiJob
            $c.RunStart.IsEnabled | Should -BeTrue
            $c.StopButton.IsEnabled | Should -BeFalse
            $c.LogBox.Text | Should -Match 'tiny: done'
        }
    }
}

Describe 'GUI background apps' {
    BeforeEach {
        InModuleScope BenchKit {
            Initialize-BenchKitGuiState
            Mock Invoke-BenchKitGuiJob { $true }
            $panel = [pscustomobject]@{ Visibility = 'Collapsed' }
            $script:BenchKitGui.Controls['AfterRunPanel'] = $panel
            $script:BenchKitGui.Controls['AfterRunText'] = [pscustomobject]@{ Text = '' }
            $script:BenchKitGui.Controls['BackgroundClosedText'] = [pscustomobject]@{ Text = '' }
            $app = { param($id, $impact, $suggested) [pscustomobject]@{ Id = $id; Name = "App $id"; Impact = $impact; Source = 'Tray'; CpuPct = 1; RamMB = 2; DiskMBps = 0; GpuPct = $null; Processes = 1; Note = ''; Suggested = $suggested } }
            Import-BenchKitGuiBackground -Kind Apps -Item @((& $app 'onedrive' 'High' $true), (& $app 'steam' 'Medium' $true), (& $app 'tiny' 'Low' $false))
        }
    }
    AfterEach { InModuleScope BenchKit { $script:BenchKitGui = $null } }

    It 'checks High and Medium impact apps, then keeps the user''s checks on a rescan' {
        InModuleScope BenchKit {
            Get-BenchKitGuiChecked -Table Background | Should -Be @('onedrive', 'steam')
            foreach ($v in $script:BenchKitGui.Tables.Background.DefaultView) { if ($v['Id'] -eq 'steam') { $v['Selected'] = $false } }
            Import-BenchKitGuiBackground -Kind Apps -Item @([pscustomobject]@{ Id = 'steam'; Name = 's'; Impact = 'High'; Source = ''; CpuPct = 9; RamMB = 1; DiskMBps = 0; GpuPct = 0; Processes = 1; Note = ''; Suggested = $true })
            Get-BenchKitGuiChecked -Table Background | Should -BeNullOrEmpty
        }
    }

    It 'asks before closing, warns about unsaved work before killing, and previews without asking' {
        InModuleScope BenchKit {
            Mock Show-BenchKitGuiConfirm { $false }
            Invoke-BenchKitGuiBackground -Action Close
            Invoke-BenchKitGuiBackground -Action Kill
            Should -Invoke Show-BenchKitGuiConfirm -Times 1 -Exactly -ParameterFilter { $Message -match 'politely' }
            Should -Invoke Show-BenchKitGuiConfirm -Times 1 -Exactly -ParameterFilter { $Message -match 'KILL' -and $Message -match 'LOST' }
            Should -Invoke Invoke-BenchKitGuiJob -Times 0 -Exactly
            Invoke-BenchKitGuiBackground -Action Preview
            Should -Invoke Invoke-BenchKitGuiJob -Times 1 -Exactly -ParameterFilter { $Arguments.Preview -and -not $Arguments.Kill -and $Script -match 'Stop-BenchKitBackgroundApp .*-WhatIf:\$Preview' }
            Mock Show-BenchKitGuiConfirm { $true }
            Invoke-BenchKitGuiBackground -Action Kill
            Should -Invoke Invoke-BenchKitGuiJob -Times 1 -Exactly -ParameterFilter { $Arguments.Kill -and @($Arguments.Id).Count -eq 2 }
        }
    }

    It 'shows the after-run prompt while apps are closed, and Keep them off only hides it' {
        InModuleScope BenchKit {
            Import-BenchKitGuiData -Kind Closed -Item @([pscustomobject]@{ Kind = 'Closed'; Value = [pscustomobject]@{ Id = 'onedrive'; Name = 'Microsoft OneDrive' } })
            $c = $script:BenchKitGui.Controls
            $c.AfterRunPanel.Visibility | Should -Be 'Visible'
            $c.BackgroundClosedText.Text | Should -Match 'Microsoft OneDrive'
            ($script:BenchKitGui.Log -join "`n") | Should -Match 'has not brought them back'
            Invoke-BenchKitGuiCommand -Name 'AfterKeepOff'
            $c.AfterRunPanel.Visibility | Should -Be 'Collapsed'
            $script:BenchKitGui.Log[-1] | Should -Match 'until you press Restore .* or Windows restarts'
            Should -Invoke Invoke-BenchKitGuiJob -Times 0 -Exactly
            Invoke-BenchKitGuiCommand -Name 'AfterRestart'
            Should -Invoke Invoke-BenchKitGuiJob -Times 1 -Exactly -ParameterFilter { $Script -match 'Start-BenchKitBackgroundApp' }
        }
    }

    It 'closes the checked apps with the run when asked, and Run again closes nothing and asks nothing' {
        InModuleScope BenchKit -Parameters @{ Class = $fakeClass } {
            param($Class)
            $script:BenchKitGui.Class = $Class
            $script:BenchKitGui.Recipes = @(Get-BenchKitRecipe -Class $Class)
            $script:BenchKitGui.Controls['RunCloseBackground'] = [pscustomobject]@{ IsChecked = $true }
            Mock Show-BenchKitGuiConfirm { $true }
            Invoke-BenchKitGuiRun
            Should -Invoke Show-BenchKitGuiConfirm -Times 1 -Exactly -ParameterFilter { $Message -match 'onedrive, steam' }
            Should -Invoke Invoke-BenchKitGuiJob -Times 1 -Exactly -ParameterFilter { ($Arguments.BackgroundId -join ',') -eq 'onedrive,steam' -and $Script -match '-AfterRun Later' }
            Invoke-BenchKitGuiCommand -Name 'AfterRunAgain'
            Should -Invoke Show-BenchKitGuiConfirm -Times 1 -Exactly
            Should -Invoke Invoke-BenchKitGuiJob -Times 1 -Exactly -ParameterFilter { -not $Arguments.BackgroundId }
        }
    }
}
