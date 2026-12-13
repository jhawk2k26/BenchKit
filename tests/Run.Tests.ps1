#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# No tool is ever started here: Invoke-BenchKitProcess is mocked to write canned
# console output, tweaks, sensors and WHEA are mocked, and results go to TestDrive.

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester block scoping')]
param()

BeforeDiscovery {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $recipeCases = (Get-Content -LiteralPath (Join-Path $repoRoot 'data/recipes.json') -Raw | ConvertFrom-Json).recipes |
        ForEach-Object { @{ Recipe = $_; Id = $_.id } }
}

BeforeAll {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $repoRoot 'src/BenchKit/BenchKit.psd1') -Force
    # Reports would download the public baselines; tests never reach the network (tests/Typical.Tests.ps1 covers it).
    Mock Get-BenchKitReportBaseline -ModuleName BenchKit { @() }
    $savedBaselinesUrl = $env:BENCHKIT_BASELINES_URL
    $env:BENCHKIT_BASELINES_URL = 'file:///benchkit-tests-no-baselines.json'
    $tools = (Get-Content -LiteralPath (Join-Path $repoRoot 'data/tools.json') -Raw | ConvertFrom-Json).tools

    $sandbox = Join-Path $TestDrive 'root'
    New-Item -ItemType Directory -Path $sandbox | Out-Null
    Copy-Item -Path (Join-Path $repoRoot 'data') -Destination $sandbox -Recurse

    $hw = [pscustomobject]@{ CpuName = 'AMD Ryzen 7 9800X3D 8-Core Processor'; CpuVendor = 'AMD'; Cores = 8; Threads = 16; PCores = $null; ECores = $null; Hybrid = $false; CacheDomains = 1; X3D = 'single'; FormFactor = 'desktop'; GpuName = 'NVIDIA GeForce RTX 5080'; GpuVendor = 'NVIDIA'; GpuGeneration = 'Blackwell'; Gpus = @() }
    $class = [pscustomobject]@{ Id = 'amd-zen5-x3d-single'; Name = 'test class'; Notes = ''; Hardware = $hw; Profile = [pscustomobject]@{ recipeOverrides = [pscustomobject]@{ quick = [pscustomobject]@{ 'yc-stress' = [pscustomobject]@{ durationSec = 120 }; pass = [pscustomobject]@{ maxCpuTempC = 90 } } } } }
    $plain = [pscustomobject]@{ Id = 'generic-safe'; Name = 'plain'; Notes = ''; Hardware = $hw; Profile = [pscustomobject]@{ recipeOverrides = [pscustomobject]@{} } }

    $cbOut = "Cinebench 2026`r`nRunning multi-threaded test...`r`nCB 2,345.67 (0.00)`r`n"
    $ycOut = ([string][char]27 + "[92mComputing...`r50%`r100%`n") + "Total Computation Time:    41.234 seconds  ( 0.687 minutes )`nStart-to-End Wall Time:    44.002 seconds`n"
    $stressOut = "Iteration: 0  Total Elapsed Time: 0.5 seconds`nBKT: Passed`nFFTv4: Passed`n"
}

AfterAll {
    $env:BENCHKIT_BASELINES_URL = $savedBaselinesUrl
    Remove-Module BenchKit -ErrorAction SilentlyContinue
}

Describe 'recipes.json' {
    It 'ships quick, standard, overnight, gpu and gpu-soak' {
        $ids = (Get-Content -LiteralPath (Join-Path $repoRoot 'data/recipes.json') -Raw | ConvertFrom-Json).recipes.id
        @($ids) | Should -Be @('quick', 'standard', 'overnight', 'gpu', 'gpu-soak')
    }

    It '<Id> has unique step ids, known kinds, automatable tools and timeouts' -ForEach $recipeCases {
        $ids = @($Recipe.steps.id)
        @($ids | Select-Object -Unique).Count | Should -Be $ids.Count
        foreach ($s in $Recipe.steps) {
            $s.kind | Should -BeIn 'idle', 'cinebench', 'ycruncher-bench', 'ycruncher-stress', 'furmark-bench', 'furmark-stress', 'blender'
            if ($s.kind -ne 'idle') {
                $t = $tools | Where-Object id -eq $s.tool
                $t | Should -Not -BeNullOrEmpty
                $t.automatable | Should -BeTrue
                $s.timeoutSec | Should -BeGreaterThan 0
            }
            if ($s.kind -in 'ycruncher-stress', 'furmark-stress') { $s.timeoutSec | Should -BeGreaterThan $s.durationSec }
        }
        $Recipe.pass.noWhea | Should -BeTrue
    }
}

Describe 'Get-BenchKitRecipe' {
    BeforeEach { Mock Get-BenchKitRoot -ModuleName BenchKit { Join-Path (Get-PSDrive TestDrive).Root 'root' } }

    It 'applies the class recipeOverrides to one step and the pass block' {
        $r = Get-BenchKitRecipe -Id quick -Class $class
        $r.Overridden | Should -BeTrue
        ($r.Steps | Where-Object id -eq 'yc-stress').durationSec | Should -Be 120
        ($r.Steps | Where-Object id -eq 'yc-stress').perTestSec | Should -Be 60
        ($r.Steps | Where-Object id -eq 'yc-bench').size | Should -Be '1b'
        $r.Pass.maxCpuTempC | Should -Be 90
        $r.Pass.noWhea | Should -BeTrue
    }

    It 'throws on an unknown recipe' {
        { Get-BenchKitRecipe -Id nope } | Should -Throw '*Unknown recipe*'
    }
}

Describe 'Step commands' {
    It 'runs Cinebench through the console-capture helper in its own console, quoting paths with spaces' {
        InModuleScope BenchKit {
            $c = Get-BenchKitStepCommand -Step ([pscustomobject]@{ id = 'cb'; kind = 'cinebench'; test = 'multi'; minDurationSec = 600 }) -ExePath 'C:\Bench Kit\tools\cinebench\Cinebench.exe' -LogDir 'C:\r'
            $c.OwnConsole | Should -BeTrue
            $c.FilePath | Should -Match 'WindowsPowerShell[\\/]v1\.0[\\/]powershell\.exe$'
            $c.Arguments | Should -Match '-File "?[^"]*Helpers[\\/]Invoke-CinebenchConsole\.ps1"? '
            $c.Arguments | Should -Match ([regex]::Escape('-Exe "C:\Bench Kit\tools\cinebench\Cinebench.exe" -TestArguments "g_CinebenchCpuXTest=true g_CinebenchMinimumTestDuration=600" -OutFile '))
            $c.Arguments | Should -Match 'cb\.out\.txt"?$'
            $s = Get-BenchKitStepCommand -Step ([pscustomobject]@{ id = 'cb'; kind = 'cinebench'; test = 'single'; minDurationSec = 0 }) -ExePath 'C:\cb\Cinebench.exe' -LogDir 'C:\r'
            $s.Arguments | Should -Match '-TestArguments "g_CinebenchCpu1Test=true" '
            (Get-BenchKitStepCommand -Step ([pscustomobject]@{ id = 'yc'; kind = 'ycruncher-bench'; size = '1b' }) -ExePath 'C:\yc\y-cruncher.exe' -LogDir 'C:\r').OwnConsole | Should -BeFalse
            { Get-BenchKitStepCommand -Step ([pscustomobject]@{ id = 'cb'; kind = 'cinebench'; test = 'gpu' }) -ExePath 'C:\x.exe' -LogDir 'C:\r' } | Should -Throw '*Unknown Cinebench test*'
        }
    }

    It 'builds y-cruncher bench and stress command lines' {
        InModuleScope BenchKit {
            $b = Get-BenchKitStepCommand -Step ([pscustomobject]@{ id = 'yc-bench'; kind = 'ycruncher-bench'; size = '2.5b' }) -ExePath 'C:\yc\y-cruncher.exe' -LogDir 'C:\my results'
            # y-cruncher runs in a visible conhost window through the console-capture helper;
            # its own arguments travel as Base64 so the quoted output path survives.
            $decode = { param($c) [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(([regex]::Match($c.Arguments, '-ArgumentsBase64 (\S+)')).Groups[1].Value)) }
            & $decode $b | Should -Be 'skip-warnings pause:-2 bench 2.5b -od:0 -o "C:\my results\yc-bench-output"'
            $b.FilePath | Should -Match 'System32[\\/]conhost\.exe$'
            $b.VisibleConsole | Should -BeTrue
            $b.OwnConsole | Should -BeFalse
            $b.Arguments | Should -Match '^\S*WindowsPowerShell[\\/]v1\.0[\\/]powershell\.exe -NoProfile '
            $b.Arguments | Should -Match '-File "?[^"]*Helpers[\\/]Invoke-ConsoleCapture\.ps1"? '
            $b.Arguments | Should -Match ([regex]::Escape('-Exe C:\yc\y-cruncher.exe '))
            $b.Arguments | Should -Match ([regex]::Escape('-OutFile "C:\my results\yc-bench.out.txt" -ExitFile "C:\my results\yc-bench.exit.txt"'))
            $b.ExitFile | Should -Be 'C:\my results\yc-bench.exit.txt'
            $b.OutFile | Should -Be 'C:\my results\yc-bench.out.txt'
            $s = Get-BenchKitStepCommand -Step ([pscustomobject]@{ id = 'st'; kind = 'ycruncher-stress'; durationSec = 300; perTestSec = 60; memory = '8G' }) -ExePath 'C:\yc\y-cruncher.exe' -LogDir 'C:\r'
            & $decode $s | Should -Be 'skip-warnings pause:-2 stress -M:8G -D:60 -TL:300'
            { Get-BenchKitStepCommand -Step ([pscustomobject]@{ id = 'x'; kind = 'ycruncher-bench'; size = '1b; calc' }) -ExePath 'C:\y.exe' -LogDir 'C:\r' } | Should -Throw '*Bad y-cruncher size*'
        }
    }

    It 'builds FurMark 2 benchmark and stress command lines' {
        InModuleScope BenchKit {
            $log = Join-Path $TestDrive 'my results'
            $exe = Join-Path $TestDrive 'furmark.exe'
            $b = Get-BenchKitStepCommand -Step ([pscustomobject]@{ id = 'fm'; kind = 'furmark-bench'; api = 'gl'; preset = '1440' }) -ExePath $exe -LogDir $log
            $b.FilePath | Should -Be $exe
            $b.Arguments | Should -Be '--demo furmark-gl --benchmark --no-score-box --p1440'
            $b.OutputDir | Should -BeNullOrEmpty
            $b.OwnConsole | Should -BeFalse
            $s = Get-BenchKitStepCommand -Step ([pscustomobject]@{ id = 'fm'; kind = 'furmark-stress'; api = 'vk'; width = 2560; height = 1440; durationSec = 600 }) -ExePath $exe -LogDir $log
            $s.Arguments | Should -Be '--demo furmark-vk --benchmark --no-score-box --width 2560 --height 1440 --duration-ms 600000 --max-time 600'
            { Get-BenchKitStepCommand -Step ([pscustomobject]@{ id = 'fm'; kind = 'furmark-bench'; preset = '720' }) -ExePath $exe -LogDir $log } | Should -Throw '*Unknown FurMark preset*'
            { Get-BenchKitStepCommand -Step ([pscustomobject]@{ id = 'fm'; kind = 'furmark-bench'; api = 'dx' }) -ExePath $exe -LogDir $log } | Should -Throw '*Unknown FurMark api*'
            { Get-BenchKitStepCommand -Step ([pscustomobject]@{ id = 'fm'; kind = 'furmark-stress'; durationSec = 1 }) -ExePath $exe -LogDir $log } | Should -Throw '*durationSec >= 10*'
        }
    }

    It 'runs Blender Benchmark through its helper with the version, device and scenes' {
        InModuleScope BenchKit {
            $log = Join-Path $TestDrive 'r'
            $exe = Join-Path $TestDrive 'benchmark-launcher-cli.exe'
            $step = [pscustomobject]@{ id = 'blender'; kind = 'blender'; blenderVersion = '4.5.0'; device = 'auto'; scenes = @('monster', 'junkshop', 'classroom') }
            $c = Get-BenchKitStepCommand -Step $step -ExePath $exe -LogDir $log
            # In a visible conhost window (the console-capture helper runs Windows PowerShell with
            # the Blender helper), so John can watch the downloads and renders.
            $c.FilePath | Should -Match 'System32[\\/]conhost\.exe$'
            $c.VisibleConsole | Should -BeTrue
            $c.ExitFile | Should -Match 'blender\.exit\.txt$'
            $c.Arguments | Should -Match '-Exe "?[^ ]*WindowsPowerShell[\\/]v1\.0[\\/]powershell\.exe"? '
            $inner = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(([regex]::Match($c.Arguments, '-ArgumentsBase64 (\S+)')).Groups[1].Value))
            $inner | Should -Match '-File "?[^"]*Helpers[\\/]Invoke-BlenderBenchmark\.ps1"? '
            $inner | Should -Match ([regex]::Escape("-Version 4.5.0 -Device auto -Scenes monster,junkshop,classroom -JsonFile "))
            $inner | Should -Match 'blender\.json"? -CacheDir "?[^"]*tools[\\/]blender-cache"?$'
            $c.OutputDir | Should -Be $log
            { Get-BenchKitStepCommand -Step ([pscustomobject]@{ id = 'b'; kind = 'blender'; blenderVersion = '4.5' }) -ExePath $exe -LogDir $log } | Should -Throw '*Bad Blender version*'
            { Get-BenchKitStepCommand -Step ([pscustomobject]@{ id = 'b'; kind = 'blender'; device = 'METAL' }) -ExePath $exe -LogDir $log } | Should -Throw '*Unknown Blender device*'
            { Get-BenchKitStepCommand -Step ([pscustomobject]@{ id = 'b'; kind = 'blender'; scenes = @('x & calc') }) -ExePath $exe -LogDir $log } | Should -Throw '*Bad Blender scene*'
        }
    }
}

Describe 'Output parsing' {
    It 'reads the CB line Cinebench 2026 really printed (2026-12-12, i9-13900K)' {
        InModuleScope BenchKit {
            # Console buffer text as the helper saves it: padded lines, then any stdout.
            $text = "`r`n`r`nCB 8665.19 (0.00)" + (' ' * 3) + "`r`n`r`n"
            (ConvertFrom-BenchKitStepOutput -Step ([pscustomobject]@{ kind = 'cinebench' }) -Text $text).Score.value | Should -Be 8665.19
        }
    }

    It 'ships the Cinebench console helper as a standalone script the module does not load' {
        $helper = Join-Path $repoRoot 'src/BenchKit/Helpers/Invoke-CinebenchConsole.ps1'
        Test-Path -LiteralPath $helper | Should -BeTrue
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseFile($helper, [ref]$null, [ref]$errors) | Out-Null
        $errors | Should -BeNullOrEmpty
        InModuleScope BenchKit { Get-Command -Name Invoke-CinebenchConsole -ErrorAction SilentlyContinue } | Should -BeNullOrEmpty
    }

    It 'reads the last Cinebench CB line, dropping thousands commas' {
        InModuleScope BenchKit -Parameters @{ Text = $cbOut } {
            param($Text)
            $p = ConvertFrom-BenchKitStepOutput -Step ([pscustomobject]@{ kind = 'cinebench' }) -Text ("CB 10.00 (0.00)`n" + $Text)
            $p.Score.value | Should -Be 2345.67
            $p.Score.higherIsBetter | Should -BeTrue
            (ConvertFrom-BenchKitStepOutput -Step ([pscustomobject]@{ kind = 'cinebench' }) -Text 'no score here').Score | Should -BeNullOrEmpty
        }
    }

    It 'reads y-cruncher Total Computation Time from console text (ANSI stripped) or the validation file' {
        InModuleScope BenchKit -Parameters @{ Text = $ycOut } {
            param($Text)
            $p = ConvertFrom-BenchKitStepOutput -Step ([pscustomobject]@{ kind = 'ycruncher-bench' }) -Text $Text
            $p.Score.value | Should -Be 41.234
            $p.Score.unit | Should -Be 's'
            $p.Score.higherIsBetter | Should -BeFalse
            $p.Error | Should -BeNullOrEmpty

            $dir = Join-Path $TestDrive 'ycv'
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $dir 'Pi - 20261212.txt') -Value "Validation Version: 1.3`nTotal Computation Time:    1,041.500 seconds"
            (ConvertFrom-BenchKitStepOutput -Step ([pscustomobject]@{ kind = 'ycruncher-bench' }) -Text '' -OutputDir $dir).Score.value | Should -Be 1041.5
        }
    }

    It 'flags y-cruncher stress errors but not "0 errors"' {
        InModuleScope BenchKit -Parameters @{ Text = $stressOut } {
            param($Text)
            (ConvertFrom-BenchKitStepOutput -Step ([pscustomobject]@{ kind = 'ycruncher-stress' }) -Text $Text).Error | Should -BeNullOrEmpty
            (ConvertFrom-BenchKitStepOutput -Step ([pscustomobject]@{ kind = 'ycruncher-stress' }) -Text "Summary: 0 errors").Error | Should -BeNullOrEmpty
            (ConvertFrom-BenchKitStepOutput -Step ([pscustomobject]@{ kind = 'ycruncher-stress' }) -Text "$Text`nFFTv4: Failed  Coefficient mismatch").Error | Should -Match 'Failed'
        }
    }

    It 'reads the SCORE line FurMark 2.10.2 really printed (2026-12-13, RTX 5080)' {
        InModuleScope BenchKit {
            # Verbatim stdout of the 1080p preset run; the first line has no newline before the block,
            # and the degree sign arrives as a broken byte.
            $text = "Fullscreen mode enabled. Resolution: 1920x1080[ Demo Quick Stats ]`r`n- demo                 : FurMark (GL) (built-in: YES)`r`n- renderer             : NVIDIA GeForce RTX 5080/PCIe/SSE2`r`n- resolution           : 1920x1080`r`n- SCORE                : 22935`r`n- duration             : 60000 ms (60.001934 sec)`r`n- FPS (min/avg/max)    : 364.000000 / 382.101562 / 385.000000`r`n- GPU 0: ASUS RTX 5080 ASTRAL OC [10DE-2C02]`r`n  .max temperature: 62" + [char]0xFFFD + "C`r`n"
            $p = ConvertFrom-BenchKitStepOutput -Step ([pscustomobject]@{ kind = 'furmark-bench' }) -Text $text
            $p.Score.value | Should -Be 22935
            $p.Score.unit | Should -Be 'pts'
            $p.Score.higherIsBetter | Should -BeTrue
            (ConvertFrom-BenchKitStepOutput -Step ([pscustomobject]@{ kind = 'furmark-stress' }) -Text "[ Demo Quick Stats ]`n- SCORE                : 17388`n").Score.value | Should -Be 17388
            # The command line echoed in FurMark's log holds "--no-score-box": not a score.
            (ConvertFrom-BenchKitStepOutput -Step ([pscustomobject]@{ kind = 'furmark-bench' }) -Text 'furmark.exe --demo furmark-gl --benchmark --no-score-box --p1080').Score | Should -BeNullOrEmpty
        }
    }

    It 'sums Blender samples per minute over the scenes, from the JSON file or mixed log text' {
        InModuleScope BenchKit {
            $step = [pscustomobject]@{ id = 'blender'; kind = 'blender'; scenes = @('monster', 'junkshop', 'classroom') }
            $json = '[{"scene":{"label":"monster"},"stats":{"samples_per_minute":5000.5}},{"scene":{"label":"junkshop"},"stats":{"samples_per_minute":2500.25}},{"scene":{"label":"classroom"},"stats":{"samples_per_minute":2000}}]'
            $dir = Join-Path $TestDrive 'blender-out'
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $dir 'blender.json') -Value $json
            $r = ConvertFrom-BenchKitStepOutput -Step $step -Text '' -OutputDir $dir
            $r.Score.value | Should -Be 9500.75
            $r.Score.unit | Should -Be 'samples/min'
            $r.Score.higherIsBetter | Should -BeTrue
            # No file: the same JSON inside the step log, wrapped in launcher chatter.
            (ConvertFrom-BenchKitStepOutput -Step $step -Text "> benchmark-launcher-cli benchmark`n$json`nBenchmark done" -OutputDir (Join-Path $TestDrive 'nope')).Score.value | Should -Be 9500.75
            # Two of three scenes: no score, and an error that says so.
            $two = '[{"stats":{"samples_per_minute":1}},{"stats":{"samples_per_minute":2}}]'
            $p = ConvertFrom-BenchKitStepOutput -Step $step -Text $two
            $p.Score | Should -BeNullOrEmpty
            $p.Error | Should -Match '2 of 3 scenes'
        }
    }

    It 'reads the JSON Blender Benchmark 3.3.0 really printed (2026-12-13, RTX 5080, OptiX)' {
        InModuleScope BenchKit {
            # Trimmed to the fields that matter; values verbatim.
            $json = @'
[
  { "blender_version": { "version": "4.5.0" }, "scene": { "label": "monster" }, "device_info": { "device_type": "OPTIX" },
    "stats": { "device_peak_memory": 1297.87, "number_of_samples": 2391, "time_for_samples": 30.044315, "samples_per_minute": 4774.946608035497, "time_limit": 30 } },
  { "blender_version": { "version": "4.5.0" }, "scene": { "label": "junkshop" }, "device_info": { "device_type": "OPTIX" },
    "stats": { "device_peak_memory": 4833.48, "number_of_samples": 1281, "time_for_samples": 30.192022, "samples_per_minute": 2545.7056171991394, "time_limit": 30 } },
  { "blender_version": { "version": "4.5.0" }, "scene": { "label": "classroom" }, "device_info": { "device_type": "OPTIX" },
    "stats": { "device_peak_memory": 1382.26, "number_of_samples": 1281, "time_for_samples": 31.092669, "samples_per_minute": 2471.9653369094817, "time_limit": 30 } }
]
'@
            $step = [pscustomobject]@{ id = 'blender'; kind = 'blender'; scenes = @('monster', 'junkshop', 'classroom') }
            (ConvertFrom-BenchKitStepOutput -Step $step -Text $json).Score.value | Should -Be 9792.62
        }
    }

    It 'explains the Windows side-by-side error a broken Blender cache gave on a real run' {
        InModuleScope BenchKit {
            $text = 'ERROR: fork/exec C:\x\blender.exe: The application has failed to start because its side-by-side configuration is incorrect.'
            $p = ConvertFrom-BenchKitStepOutput -Step ([pscustomobject]@{ id = 'blender'; kind = 'blender'; scenes = @('monster') }) -Text $text
            $p.Score | Should -BeNullOrEmpty
            $p.Error | Should -Match 'blender-cache'
        }
    }

    It 'ships the Blender helper as a standalone script that parses' {
        $helper = Join-Path $repoRoot 'src/BenchKit/Helpers/Invoke-BlenderBenchmark.ps1'
        $errors = $null
        [void][Management.Automation.Language.Parser]::ParseFile($helper, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
    }
}

Describe 'Sensors and status rules' {
    It 'keeps peak temperatures and the lowest performance limit' {
        InModuleScope BenchKit {
            $s = [pscustomobject]@{ Samples = 0; PeakCpuTempC = $null; PeakGpuTempC = $null; MinPerfLimitPct = $null }
            Add-BenchKitSensorSample -Session $s -Sample ([pscustomobject]@{ CpuTempC = 61.24; GpuTempC = $null; PerfLimitPct = 100 })
            Add-BenchKitSensorSample -Session $s -Sample ([pscustomobject]@{ CpuTempC = 88.06; GpuTempC = 70; PerfLimitPct = 93 })
            Add-BenchKitSensorSample -Session $s -Sample ([pscustomobject]@{ CpuTempC = 70; GpuTempC = 65; PerfLimitPct = $null })
            $s.Samples | Should -Be 3
            $s.PeakCpuTempC | Should -Be 88.1
            $s.PeakGpuTempC | Should -Be 70
            $s.MinPerfLimitPct | Should -Be 93
        }
    }

    It 'reports the last line a running tool wrote, from its newest log, without the progress bar drawing' {
        InModuleScope BenchKit {
            $out = Join-Path $TestDrive 'blender.out.txt'
            $err = Join-Path $TestDrive 'blender.err.txt'
            # Blender's first run (2026-12-13): download progress redrawn with carriage returns.
            [IO.File]::WriteAllText($out, "Device auto-picked: OPTIX`r`nDownloading scene junkshop`r`n[=====>          ] 1000 / 352488041 0.00%`r[==============>  ] 344145447 / 352488041 97.63%")
            Set-Content -LiteralPath $err -Value ''
            Get-BenchKitProcessStatusLine -Path @($out, $err) | Should -Be '344145447 / 352488041 97.63%'
            Start-Sleep -Milliseconds 50
            Set-Content -LiteralPath $err -Value "Warming up monster`nBenchmarking junkshop"
            (Get-Item -LiteralPath $err).LastWriteTimeUtc = (Get-Item -LiteralPath $out).LastWriteTimeUtc.AddSeconds(5)
            Get-BenchKitProcessStatusLine -Path @($out, $err) | Should -Be 'Benchmarking junkshop'
            Get-BenchKitProcessStatusLine -Path @((Join-Path $TestDrive 'missing.txt')) | Should -BeNullOrEmpty
            Get-BenchKitProcessStatusLine -Path @() | Should -BeNullOrEmpty
        }
    }

    It 'picks GPU core, hot spot, memory, power, clock and load out of LHM sensors and keeps the peaks' {
        InModuleScope BenchKit {
            $mk = { param($t, $n, $v) [pscustomobject]@{ SensorType = $t; Name = $n; Value = $v } }
            $first = @(
                (& $mk 'Temperature' 'GPU Core' 61.24), (& $mk 'Temperature' 'GPU Hot Spot' 72.0), (& $mk 'Temperature' 'GPU Memory Junction' 68),
                (& $mk 'Power' 'GPU Package' 301.4), (& $mk 'Clock' 'GPU Core' 2850), (& $mk 'Clock' 'GPU Memory' 15000), (& $mk 'Load' 'GPU Core' 99), (& $mk 'Load' 'GPU Memory' 40)
            )
            $r = ConvertTo-BenchKitGpuReading -Sensor $first
            $r.CoreTempC | Should -Be 61.2
            $r.HotSpotC | Should -Be 72
            $r.MemoryTempC | Should -Be 68
            $r.PowerW | Should -Be 301.4
            $r.CoreClockMHz | Should -Be 2850
            $r.LoadPct | Should -Be 99
            Mock Test-BenchKitAdmin { $false }
            $session = Open-BenchKitSensor -LibraryPath (Join-Path $TestDrive 'none-such.dll')
            $session.Source | Should -Be 'none'
            Add-BenchKitSensorSample -Session $session -Sample ([pscustomobject]@{ CpuTempC = 70; GpuTempC = 72; Gpu = $r; PerfLimitPct = 100 })
            $cooler = ConvertTo-BenchKitGpuReading -Sensor @((& $mk 'Temperature' 'GPU Core' 55), (& $mk 'Power' 'GPU Package' 350))
            Add-BenchKitSensorSample -Session $session -Sample ([pscustomobject]@{ CpuTempC = 60; GpuTempC = 55; Gpu = $cooler; PerfLimitPct = 100 })
            $data = ConvertTo-BenchKitGpuSensorData -Peak $session.Gpu
            $data.peakCoreTempC | Should -Be 61.2
            $data.peakPowerW | Should -Be 350
            $data.peakHotSpotC | Should -Be 72
            ConvertTo-BenchKitGpuSensorData -Peak (Get-BenchKitBlankGpuReading) | Should -BeNullOrEmpty
            (ConvertTo-BenchKitGpuReading -Sensor @()).CoreTempC | Should -BeNullOrEmpty
        }
    }

    It 'keeps each step''s own peaks once a step is marked' {
        InModuleScope BenchKit {
            $s = [pscustomobject]@{ Samples = 0; PeakCpuTempC = $null; PeakGpuTempC = $null; MinPerfLimitPct = $null }
            Add-BenchKitSensorSample -Session $s -Sample ([pscustomobject]@{ CpuTempC = 90; GpuTempC = 60; PerfLimitPct = 100 })
            Enter-BenchKitSensorStep -Session $s
            $s.StepPeakCpuTempC | Should -BeNullOrEmpty
            Add-BenchKitSensorSample -Session $s -Sample ([pscustomobject]@{ CpuTempC = 71.26; GpuTempC = 40; PerfLimitPct = 100 })
            Add-BenchKitSensorSample -Session $s -Sample ([pscustomobject]@{ CpuTempC = 65; GpuTempC = 45; PerfLimitPct = 100 })
            $s.StepPeakCpuTempC | Should -Be 71.3
            $s.StepPeakGpuTempC | Should -Be 45
            $s.PeakCpuTempC | Should -Be 90
            Enter-BenchKitSensorStep -Session $s
            $s.StepPeakCpuTempC | Should -BeNullOrEmpty
            { Enter-BenchKitSensorStep -Session $null } | Should -Not -Throw
        }
    }

    It 'closes only processes running from the tool''s own folder, and refuses broad folders' {
        InModuleScope BenchKit {
            Mock Invoke-BenchKitKillTree { }
            Mock Get-Process {
                @([pscustomobject]@{ Id = 11; ProcessName = 'Cinebench'; Path = 'C:\Bench Kit\tools\cinebench\Cinebench.exe' },
                    [pscustomobject]@{ Id = 12; ProcessName = 'Redshift'; Path = 'C:\Bench Kit\tools\cinebench\bin\rs.exe' },
                    [pscustomobject]@{ Id = 13; ProcessName = 'other'; Path = 'C:\Bench Kit\tools\cinebench-old\x.exe' },
                    [pscustomobject]@{ Id = 14; ProcessName = 'nopath'; Path = $null })
            }
            $closed = @(Close-BenchKitToolProcess -ExePath 'C:\Bench Kit\tools\cinebench\Cinebench.exe')
            $closed | Should -Be @('Cinebench', 'Redshift')
            Should -Invoke Invoke-BenchKitKillTree -Times 2 -Exactly
            Should -Invoke Invoke-BenchKitKillTree -Times 1 -ParameterFilter { $ProcessId -eq 12 }
            @(Close-BenchKitToolProcess -ExePath 'C:\tool.exe').Count | Should -Be 0
            Should -Invoke Invoke-BenchKitKillTree -Times 2 -Exactly
        }
    }

    It 'finds the LHM library in user-scope and machine-scope winget portable folders' -Skip:($env:OS -ne 'Windows_NT') {
        $saved = @{ LOCALAPPDATA = $env:LOCALAPPDATA; ProgramFiles = $env:ProgramFiles; PF86 = ${env:ProgramFiles(x86)} }
        $base = Join-Path (Get-PSDrive TestDrive).Root 'lhm-find'
        try {
            $env:LOCALAPPDATA = Join-Path $base 'local'
            $env:ProgramFiles = Join-Path $base 'pf'
            ${env:ProgramFiles(x86)} = Join-Path $base 'pf86'
            InModuleScope BenchKit { Find-BenchKitLhmLibrary } | Should -BeNullOrEmpty
            $machine = Join-Path $base 'pf\WinGet\Packages\LibreHardwareMonitor.LibreHardwareMonitor_Microsoft.Winget.Source_8wekyb3d8bbwe'
            New-Item -ItemType Directory -Path $machine -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $machine 'LibreHardwareMonitorLib.dll') -Value 'x'
            InModuleScope BenchKit { Find-BenchKitLhmLibrary } | Should -Be (Join-Path $machine 'LibreHardwareMonitorLib.dll')
            $user = Join-Path $base 'local\Microsoft\WinGet\Packages\LibreHardwareMonitor.LibreHardwareMonitor_Microsoft.Winget.Source_8wekyb3d8bbwe'
            New-Item -ItemType Directory -Path $user -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $user 'LibreHardwareMonitorLib.dll') -Value 'x'
            InModuleScope BenchKit { Find-BenchKitLhmLibrary } | Should -Be (Join-Path $user 'LibreHardwareMonitorLib.dll')
        }
        finally {
            $env:LOCALAPPDATA = $saved.LOCALAPPDATA
            $env:ProgramFiles = $saved.ProgramFiles
            ${env:ProgramFiles(x86)} = $saved.PF86
        }
    }

    It 'decides Pass, Fail, Incomplete and Aborted' {
        InModuleScope BenchKit {
            $ok = [pscustomobject]@{ id = 'a'; status = 'Pass'; message = '' }
            $none = [pscustomobject]@{ Readable = $true; Events = @() }
            $one = [pscustomobject]@{ Readable = $true; Events = @([pscustomobject]@{ id = 19 }) }
            $pass = [pscustomobject]@{ noWhea = $true; maxCpuTempC = 90 }
            $hot = [pscustomobject]@{ PeakCpuTempC = 95 }
            $cool = [pscustomobject]@{ PeakCpuTempC = 80 }
            (Get-BenchKitRunStatus -Steps @($ok) -Whea $none -Sensors $cool -Pass $pass -ExpectedSteps 1).Status | Should -Be 'Pass'
            (Get-BenchKitRunStatus -Steps @($ok) -Whea $one -Sensors $cool -Pass $pass -ExpectedSteps 1).Status | Should -Be 'Fail'
            (Get-BenchKitRunStatus -Steps @($ok) -Whea $none -Sensors $hot -Pass $pass -ExpectedSteps 1).Status | Should -Be 'Fail'
            (Get-BenchKitRunStatus -Steps @($ok) -Whea $none -Sensors ([pscustomobject]@{ PeakCpuTempC = $null }) -Pass $pass -ExpectedSteps 1).Status | Should -Be 'Incomplete'
            (Get-BenchKitRunStatus -Steps @($ok, [pscustomobject]@{ id = 'b'; status = 'Skipped'; message = 'x' }) -Whea $none -Sensors $cool -Pass $pass -ExpectedSteps 2).Status | Should -Be 'Incomplete'
            (Get-BenchKitRunStatus -Steps @($ok) -Whea ([pscustomobject]@{ Readable = $false; Events = @() }) -Sensors $cool -Pass $pass -ExpectedSteps 1).Status | Should -Be 'Incomplete'
            (Get-BenchKitRunStatus -Steps @($ok) -Whea $none -Sensors $cool -Pass $pass -ExpectedSteps 3 -Aborted).Status | Should -Be 'Aborted'
            (Get-BenchKitRunStatus -Steps @($ok) -Whea $one -Sensors $cool -Pass $pass -ExpectedSteps 3 -Aborted).Status | Should -Be 'Fail'
        }
    }
}

Describe 'Invoke-BenchKitRun' {
    BeforeEach {
        $root = Join-Path (Get-PSDrive TestDrive).Root 'root'
        Remove-Item -LiteralPath (Join-Path $root 'results') -Recurse -Force -ErrorAction SilentlyContinue
        Mock Get-BenchKitRoot -ModuleName BenchKit { Join-Path (Get-PSDrive TestDrive).Root 'root' }
        Mock Get-BenchKitTool -ModuleName BenchKit {
            foreach ($i in $Id) { [pscustomobject]@{ Id = $i; Name = $i; Installed = $true; Path = "C:\Bench Kit\tools\$i\$i.exe" } }
        }
        Mock Invoke-BenchKitTweak -ModuleName BenchKit { @([pscustomobject]@{ Id = 'no-sleep-during-run'; Name = 'n'; Status = 'Applied'; Message = '30 -> 0' }, [pscustomobject]@{ Id = 'no-display-off-during-run'; Name = 'd'; Status = 'AlreadySet'; Message = '' }) }
        Mock Undo-BenchKitTweak -ModuleName BenchKit { foreach ($i in $Id) { [pscustomobject]@{ Id = $i; Name = $i; Status = 'Undone'; Message = '' } } }
        Mock Get-BenchKitTweak -ModuleName BenchKit { [pscustomobject]@{ Id = 'no-sleep-during-run'; Name = 'n'; Current = '30'; Target = '0' } }
        Mock Open-BenchKitSensor -ModuleName BenchKit { [pscustomobject]@{ Source = 'LibreHardwareMonitor'; Computer = $null; LastRead = [datetime]::MinValue; IntervalSec = 0; Samples = 0; PeakCpuTempC = $null; PeakGpuTempC = $null; MinPerfLimitPct = $null; Warnings = (New-Object System.Collections.Generic.List[string]) } }
        Mock Get-BenchKitSensorSample -ModuleName BenchKit { [pscustomobject]@{ CpuTempC = 82.5; GpuTempC = 55; PerfLimitPct = 100 } }
        # Mock bodies run in this file's scope; private helpers are reached through the module.
        Mock Invoke-BenchKitWait -ModuleName BenchKit { & (Get-Module BenchKit) { Read-BenchKitSensor -Session $args[0] -Force } $Sensor; 1.0 }
        Mock Get-BenchKitWheaEvent -ModuleName BenchKit { [pscustomobject]@{ Readable = $true; Events = @() } }
        Mock Invoke-BenchKitProcess -ModuleName BenchKit {
            & (Get-Module BenchKit) { Read-BenchKitSensor -Session $args[0] -Force } $Sensor
            $text = if ($Command.OutFile -match 'cb-') { $cbOut } elseif ($Command.OutFile -match 'yc-bench') { $ycOut } else { $stressOut }
            [IO.File]::WriteAllText($Command.OutFile, $text)
            [pscustomobject]@{ ExitCode = 0; TimedOut = $false; DurationSec = 12.5 }
        }
    }

    It '-WhatIf lists steps and tweaks, runs nothing and writes nothing' {
        $r = @(Invoke-BenchKitRun -Class $plain -WhatIf)
        @($r | Where-Object Status -eq 'WhatIf').Count | Should -Be 5
        Should -Invoke Invoke-BenchKitProcess -ModuleName BenchKit -Times 0
        Should -Invoke Invoke-BenchKitTweak -ModuleName BenchKit -Times 0
        Test-Path (Join-Path $root 'results') | Should -BeFalse
    }

    It 'runs the quick recipe, undoes only the tweaks it applied, and writes JSON and HTML' {
        $r = Invoke-BenchKitRun -Class $plain -Notes 'stock <b>clocks</b>' -Confirm:$false
        $r.status | Should -Be 'Pass'
        @($r.steps).Count | Should -Be 4
        ($r.steps | Where-Object id -eq 'cb-multi').score.value | Should -Be 2345.67
        ($r.steps | Where-Object id -eq 'yc-bench').score.value | Should -Be 41.234
        $r.sensors.peakCpuTempC | Should -Be 82.5
        ($r.steps | Where-Object id -eq 'yc-bench').peakCpuTempC | Should -Be 82.5
        ($r.steps | Where-Object id -eq 'idle').peakGpuTempC | Should -Be 55
        Should -Invoke Undo-BenchKitTweak -ModuleName BenchKit -Times 1 -ParameterFilter { (@($Id) -join ',') -eq 'no-sleep-during-run' }
        @($r.tweaks | Where-Object status -eq 'Undone').id | Should -Be 'no-sleep-during-run'

        Test-Path $r.ResultPath | Should -BeTrue
        $saved = Get-Content $r.ResultPath -Raw
        $saved | Should -Not -Match 'Bench Kit\\\\tools'
        $saved | Should -Not -Match ([regex]::Escape(((Get-PSDrive TestDrive).Root -replace '\\', '\\')))
        ($saved | ConvertFrom-Json).PSObject.Properties.Name | Should -Not -Contain 'ResultPath'
        # The crash marker is gone once the result is saved.
        Test-Path (Join-Path ([IO.Path]::ChangeExtension($r.ResultPath, $null).TrimEnd('.')) 'progress.json') | Should -BeFalse
        $html = Get-Content $r.ReportPath -Raw
        $html | Should -Match '2345.67'
        $html | Should -Match '<th>Peak CPU \(C\)</th>'
        $html | Should -Match '<td>82.5</td>'
        $html | Should -Match 'stock &lt;b&gt;clocks&lt;/b&gt;'
        $html | Should -Not -Match '<script'
        Test-Path (Join-Path $root "results/$([IO.Path]::GetFileNameWithoutExtension($r.ResultPath))/cb-multi.out.txt") | Should -BeTrue
    }

    It 'fails the run on a WHEA event' {
        Mock Get-BenchKitWheaEvent -ModuleName BenchKit { [pscustomobject]@{ Readable = $true; Events = @([pscustomobject]@{ time = 't'; id = 19; level = 'Warning'; message = 'A corrected hardware error has occurred.' }) } }
        $r = Invoke-BenchKitRun -Class $plain -Confirm:$false
        $r.status | Should -Be 'Fail'
        $r.whea.count | Should -Be 1
        $r.reasons -join ' ' | Should -Match 'WHEA'
    }

    It 'applies the profile temperature limit' {
        $r = Invoke-BenchKitRun -Class $class -Confirm:$false
        $r.status | Should -Be 'Pass'
        Mock Get-BenchKitSensorSample -ModuleName BenchKit { [pscustomobject]@{ CpuTempC = 96; GpuTempC = $null; PerfLimitPct = 80 } }
        $r = Invoke-BenchKitRun -Class $class -Confirm:$false -WarningAction SilentlyContinue
        $r.status | Should -Be 'Fail'
        $r.sensors.minPerfLimitPct | Should -Be 80
    }

    It 'skips steps whose tool is missing and reports Incomplete' {
        Mock Get-BenchKitTool -ModuleName BenchKit { foreach ($i in $Id) { [pscustomobject]@{ Id = $i; Name = $i; Installed = ($i -ne 'cinebench'); Path = $(if ($i -ne 'cinebench') { "C:\t\$i.exe" }) } } }
        $r = Invoke-BenchKitRun -Class $plain -Confirm:$false -WarningAction SilentlyContinue
        $r.status | Should -Be 'Incomplete'
        ($r.steps | Where-Object id -eq 'cb-multi').status | Should -Be 'Skipped'
        ($r.steps | Where-Object id -eq 'cb-multi').message | Should -Match 'Install-BenchKitTool -Id cinebench'
    }

    It 'marks a step Unknown when no score is printed, and Fail on a non-zero exit' {
        Mock Invoke-BenchKitProcess -ModuleName BenchKit {
            [IO.File]::WriteAllText($Command.OutFile, 'nothing useful')
            $code = if ($Command.OutFile -match 'stress') { 3 } else { 0 }
            [pscustomobject]@{ ExitCode = $code; TimedOut = $false; DurationSec = 1 }
        }
        $r = Invoke-BenchKitRun -Class $plain -Confirm:$false -WarningAction SilentlyContinue
        ($r.steps | Where-Object id -eq 'cb-multi').status | Should -Be 'Unknown'
        ($r.steps | Where-Object id -eq 'yc-stress').status | Should -Be 'Fail'
        $r.status | Should -Be 'Fail'
    }

    It 'keeps running when the tweaks cannot be applied' {
        Mock Invoke-BenchKitTweak -ModuleName BenchKit { throw 'restore point needs an elevated session' }
        $r = Invoke-BenchKitRun -Class $plain -Confirm:$false -WarningAction SilentlyContinue
        $r.status | Should -Be 'Pass'
        $r.tweaks[0].status | Should -Be 'Failed'
        Should -Invoke Undo-BenchKitTweak -ModuleName BenchKit -Times 0
    }

    It 'still undoes tweaks and writes an Aborted result when a step blows up the run' {
        Mock Invoke-BenchKitStep -ModuleName BenchKit { if ($Step.id -eq 'yc-bench') { throw 'stopped' } [pscustomobject]@{ id = $Step.id; name = $Step.name; kind = $Step.kind; tool = $null; settings = [pscustomobject]@{}; status = 'Pass'; score = $null; exitCode = 0; durationSec = 1; message = '' } }
        { Invoke-BenchKitRun -Class $plain -Confirm:$false } | Should -Throw '*stopped*'
        Should -Invoke Undo-BenchKitTweak -ModuleName BenchKit -Times 1
        $file = Get-ChildItem (Join-Path $root 'results') -Filter '*.json' | Select-Object -First 1
        $saved = Get-Content $file.FullName -Raw | ConvertFrom-Json
        $saved.status | Should -Be 'Aborted'
        @($saved.steps).Count | Should -Be 2
    }

    It 'writes JSON that matches schema/result.schema.json' -Skip:($PSVersionTable.PSVersion.Major -lt 7) {
        $r = Invoke-BenchKitRun -Class $class -Confirm:$false
        $schema = Get-Content -LiteralPath (Join-Path $repoRoot 'schema/result.schema.json') -Raw
        Get-Content $r.ResultPath -Raw | Test-Json -Schema $schema | Should -BeTrue
    }

    Context 'background apps' {
        BeforeEach {
            $block = [pscustomobject][ordered]@{ closed = @('Microsoft OneDrive'); notClosed = @(); cameBack = @(); stillClosed = @('Microsoft OneDrive'); loadBefore = [pscustomobject]@{ cpuPct = 9.5; ramMB = 8000 }; loadAfter = [pscustomobject]@{ cpuPct = 2.5; ramMB = 7600 } }
            Mock Close-BenchKitRunBackground -ModuleName BenchKit { $block }
            Mock Read-BenchKitBackgroundStore -ModuleName BenchKit { [pscustomobject]@{ id = 'onedrive'; name = 'Microsoft OneDrive'; path = 'C:\x\OneDrive.exe' } }
            Mock Start-BenchKitBackgroundApp -ModuleName BenchKit { [pscustomobject]@{ Id = 'onedrive'; Name = 'Microsoft OneDrive'; Status = 'Restarted'; Message = '' } }
            Mock Test-BenchKitInteractive -ModuleName BenchKit { $false }
        }

        It 'closes the picked apps, records names and load, and restarts them with -AfterRun Restart' {
            $r = Invoke-BenchKitRun -Class $plain -BackgroundId onedrive -AfterRun Restart -Confirm:$false
            Should -Invoke Close-BenchKitRunBackground -ModuleName BenchKit -Times 1 -Exactly -ParameterFilter { $Id -contains 'onedrive' }
            $saved = Get-Content $r.ResultPath -Raw | ConvertFrom-Json
            $saved.background.closed | Should -Be 'Microsoft OneDrive'
            $saved.background.loadAfter.cpuPct | Should -Be 2.5
            (Get-Content $r.ReportPath -Raw) | Should -Match 'Background apps'
            Should -Invoke Start-BenchKitBackgroundApp -ModuleName BenchKit -Times 1 -Exactly
        }

        It 'keeps them off, with a warning, when nobody can be asked' {
            $null = Invoke-BenchKitRun -Class $plain -CloseBackground -Confirm:$false -WarningVariable w -WarningAction SilentlyContinue
            ($w -join ' ') | Should -Match 'Still closed: Microsoft OneDrive.*Windows restarts'
            Should -Invoke Start-BenchKitBackgroundApp -ModuleName BenchKit -Times 0
        }

        It 'asks in a console, and Run again repeats the recipe with the apps still closed' {
            Mock Test-BenchKitInteractive -ModuleName BenchKit { $true }
            $script:asked = 0
            Mock Read-BenchKitBackgroundChoice -ModuleName BenchKit { $script:asked++; if ($script:asked -eq 1) { 'Again' } else { 'KeepOff' } }
            $r = @(Invoke-BenchKitRun -Class $plain -CloseBackground -Confirm:$false -WarningAction SilentlyContinue)
            @($r | Where-Object { $_.PSObject.Properties['ResultPath'] }).Count | Should -Be 2
            Should -Invoke Close-BenchKitRunBackground -ModuleName BenchKit -Times 1 -Exactly
            Should -Invoke Read-BenchKitBackgroundChoice -ModuleName BenchKit -Times 2 -Exactly
            $r[1].background.closed | Should -BeNullOrEmpty
            $r[1].background.stillClosed | Should -Be 'Microsoft OneDrive'
        }

        It 'Later leaves the question to the window' {
            $null = Invoke-BenchKitRun -Class $plain -AfterRun Later -Confirm:$false -WarningVariable w -WarningAction SilentlyContinue
            ($w -join ' ') | Should -Not -Match 'Still closed'
            Should -Invoke Close-BenchKitRunBackground -ModuleName BenchKit -Times 0
        }
    }
}

Describe 'Results: list, notes, report, compare' {
    BeforeAll {
        $dir = Join-Path $TestDrive 'root/results'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $mk = {
            param($stamp, $cb, $yc, $temp)
            $o = [ordered]@{
                schemaVersion = 1; benchkitVersion = '2.0.0'; startedAt = 's'; endedAt = 'e'; status = 'Pass'; reasons = @()
                recipe = @{ id = 'quick'; name = 'Quick' }; class = @{ id = 'c'; name = 'c' }; hardware = @{ CpuName = 'cpu' }
                steps = @(
                    @{ id = 'cb-multi'; name = 'cb'; kind = 'cinebench'; status = 'Pass'; score = @{ value = $cb; unit = 'pts'; higherIsBetter = $true }; durationSec = 1; message = '' },
                    @{ id = 'yc-bench'; name = 'yc'; kind = 'ycruncher-bench'; status = 'Pass'; score = @{ value = $yc; unit = 's'; higherIsBetter = $false }; durationSec = 1; message = '' },
                    @{ id = 'yc-stress'; name = 'st'; kind = 'ycruncher-stress'; status = 'Pass'; score = $null; durationSec = 1; message = '' })
                sensors = @{ source = 'x'; samples = 1; peakCpuTempC = $temp; peakGpuTempC = $null; minPerfLimitPct = $null; warnings = @() }
                whea = @{ readable = $true; count = 0; events = @() }; tweaks = @(); notes = ''
            }
            $p = Join-Path $dir "$stamp.json"
            [IO.File]::WriteAllText($p, ($o | ConvertTo-Json -Depth 8))
            $p
        }
        $before = & $mk '20261210-100000' 2000 50 85
        $after = & $mk '20261211-100000' 2100 50.5 80
    }
    BeforeEach { Mock Get-BenchKitRoot -ModuleName BenchKit { Join-Path (Get-PSDrive TestDrive).Root 'root' } }

    It 'lists results newest first' {
        $list = @(Get-BenchKitResult)
        $list[0].ResultPath | Should -Be $after
        @(Get-BenchKitResult -Last 1).Count | Should -Be 1
    }

    It 'compares using each metric direction and the tolerance' {
        $c = @(Compare-BenchKitResult -Reference $before -Difference $after)
        ($c | Where-Object Metric -eq 'cb-multi').Verdict | Should -Be 'Better'
        ($c | Where-Object Metric -eq 'cb-multi').DeltaPct | Should -Be 5
        ($c | Where-Object Metric -eq 'yc-bench').Verdict | Should -Be 'Same'
        ($c | Where-Object Metric -eq 'peak CPU temp').Verdict | Should -Be 'Better'
        ($c | Where-Object Metric -eq 'yc-stress').Unit | Should -Be 'status'
        (@(Compare-BenchKitResult $before $after -Tolerance 0.5) | Where-Object Metric -eq 'yc-bench').Verdict | Should -Be 'Worse'
    }

    It 'sets and appends notes, and rewrites the report' {
        Set-BenchKitResultNote -Path $before -Notes 'first' -WhatIf | Out-Null
        (Get-Content $before -Raw | ConvertFrom-Json).notes | Should -Be ''
        Set-BenchKitResultNote -Path $before -Notes 'first' | Out-Null
        Get-BenchKitResult -Path $before | Set-BenchKitResultNote -Notes 'second' -Append | Out-Null
        $saved = Get-Content $before -Raw | ConvertFrom-Json
        $saved.notes | Should -Match '^first\r?\nsecond$'
        $saved.PSObject.Properties.Name | Should -Not -Contain 'ResultPath'
        Get-Content ([IO.Path]::ChangeExtension($before, '.html')) -Raw | Should -Match 'second'
    }

    It 'exports a report from a path' {
        $out = Export-BenchKitReport -Path $after
        $out | Should -Be ([IO.Path]::ChangeExtension($after, '.html'))
        Get-Content $out -Raw | Should -Match '<!DOCTYPE html>'
    }
}
