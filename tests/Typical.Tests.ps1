#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# "Your score vs typical". The baselines come from a local file: URL (the real download
# is a GET of the same text) or a mocked download; nothing reaches the network. The repo
# root is a TestDrive copy, so state/baselines.json never touches the real one.

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester block scoping')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers only write to TestDrive')]
param()

BeforeAll {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $repoRoot 'src/BenchKit/BenchKit.psd1') -Force
    $sandbox = Join-Path $TestDrive 'root'
    New-Item -ItemType Directory -Path (Join-Path $sandbox 'results') -Force | Out-Null
    Copy-Item -Path (Join-Path $repoRoot 'data') -Destination $sandbox -Recurse
    $savedBaselinesUrl = $env:BENCHKIT_BASELINES_URL
    $fixture = Join-Path $TestDrive 'baselines.json'
    $fixtureUrl = ([Uri]$fixture).AbsoluteUri
    $cachePath = Join-Path $sandbox 'state/baselines.json'

    function Set-Baseline {
        param([object[]]$Baselines = @(), [object[]]$Waiting = @())
        $b = [ordered]@{ schemaVersion = 1; generatedAt = '2026-12-13T21:26:10.462Z'; minSamples = 5; resultsTotal = 40; resultsCounted = 30; baselines = @($Baselines); waiting = @($Waiting) }
        [IO.File]::WriteAllText($fixture, ([pscustomobject]$b | ConvertTo-Json -Depth 6))
    }
    function New-Group {
        param([string]$Step = 'cb-multi', [string]$Recipe = 'quick', [int]$N = 12, [double]$Median = 1000, [double]$P25 = 900, [double]$P75 = 1100, [string]$Unit = 'pts', [bool]$Higher = $true, [string]$Class = 'amd-zen5')
        [pscustomobject]@{ class = $Class; recipe = $Recipe; step = $Step; kind = 'cinebench'; tool = 'cinebench'; unit = $Unit; higherIsBetter = $Higher; n = $N; median = $Median; p25 = $P25; p75 = $P75; iqr = $P75 - $P25; peakCpuTempC = $null }
    }
    function New-Result {
        param([double]$Cb = 1200, [double]$Yc = 50, [bool]$Overridden = $false)
        [pscustomobject]@{
            schemaVersion = 1; status = 'Pass'; recipe = [pscustomobject]@{ id = 'quick'; name = 'Quick'; overridden = $Overridden }; class = [pscustomobject]@{ id = 'amd-zen5'; name = 'AMD Zen 5' }
            steps = @(
                [pscustomobject]@{ id = 'idle'; name = 'Idle'; tool = $null; status = 'Pass'; score = $null },
                [pscustomobject]@{ id = 'cb-multi'; name = 'Cinebench'; tool = 'cinebench'; status = 'Pass'; score = [pscustomobject]@{ value = $Cb; unit = 'pts'; higherIsBetter = $true } },
                [pscustomobject]@{ id = 'yc-bench'; name = 'y-cruncher'; tool = 'ycruncher'; status = 'Pass'; score = [pscustomobject]@{ value = $Yc; unit = 's'; higherIsBetter = $false } }
            )
        }
    }
}

AfterAll {
    $env:BENCHKIT_BASELINES_URL = $savedBaselinesUrl
    Remove-Module BenchKit -ErrorAction SilentlyContinue
}

Describe 'Compare-BenchKitBaseline' {
    BeforeEach {
        Mock Get-BenchKitRoot -ModuleName BenchKit { Join-Path (Get-PSDrive TestDrive).Root 'root' }
        Remove-Item -LiteralPath (Join-Path $sandbox 'state') -Recurse -Force -ErrorAction SilentlyContinue
        $env:BENCHKIT_BASELINES_URL = $fixtureUrl
    }

    It 'puts a higher-is-better score next to its exact group and caches the download' {
        Set-Baseline -Baselines @(New-Group)
        $rows = @(Compare-BenchKitBaseline -Result (New-Result -Cb 1200))
        $rows.Count | Should -Be 2 -Because 'only scored steps get a row'
        $cb = $rows | Where-Object Step -eq 'cb-multi'
        $cb.Median | Should -Be 1000
        $cb.Samples | Should -Be 12
        $cb.DiffPct | Should -Be 20
        $cb.Band | Should -Be 'Top 25%'
        $cb.Verdict | Should -Be 'Better than typical'
        $cb.Match | Should -Be 'Exact'
        $cb.BaselineSource | Should -Be 'Download'
        Test-Path -LiteralPath $cachePath | Should -BeTrue
        (Get-Content -LiteralPath $cachePath -Raw | ConvertFrom-Json).url | Should -Be $fixtureUrl
    }

    It 'calls a value inside the middle half Typical' {
        Set-Baseline -Baselines @(New-Group)
        $cb = Compare-BenchKitBaseline -Result (New-Result -Cb 950) | Where-Object Step -eq 'cb-multi'
        $cb.Verdict | Should -Be 'Typical'
        $cb.Band | Should -Be 'Lower middle'
        $cb.DiffPct | Should -Be -5
    }

    It 'treats lower-is-better metrics (y-cruncher seconds) the right way round' {
        Set-Baseline -Baselines @(New-Group -Step 'yc-bench' -Unit 's' -Higher $false -Median 60 -P25 55 -P75 65)
        $fast = Compare-BenchKitBaseline -Result (New-Result -Yc 50) | Where-Object Step -eq 'yc-bench'
        $fast.Verdict | Should -Be 'Better than typical'
        $fast.Band | Should -Be 'Top 25%'
        $fast.DiffPct | Should -Be -16.7
        $slow = Compare-BenchKitBaseline -Result (New-Result -Yc 70) | Where-Object Step -eq 'yc-bench'
        $slow.Verdict | Should -Be 'Worse than typical'
        $slow.Band | Should -Be 'Bottom 25%'
        $quick = Compare-BenchKitBaseline -Result (New-Result -Yc 58) | Where-Object Step -eq 'yc-bench'
        $quick.Band | Should -Be 'Upper middle'
    }

    It 'says No data for every score when the baselines are empty (the live file today)' {
        Set-Baseline
        $rows = @(Compare-BenchKitBaseline -Result (New-Result))
        $rows.Count | Should -Be 2
        foreach ($r in $rows) {
            $r.Verdict | Should -Be 'No data'
            $r.Median | Should -BeNullOrEmpty
            $r.Note | Should -Match 'No shared results yet'
        }
    }

    It 'hides groups below the minimum sample count and says how many there are' {
        Set-Baseline -Baselines @(New-Group -N 3) -Waiting @([pscustomobject]@{ class = 'amd-zen5'; recipe = 'quick'; step = 'cb-multi'; n = 3 })
        $cb = Compare-BenchKitBaseline -Result (New-Result) | Where-Object Step -eq 'cb-multi'
        $cb.Verdict | Should -Be 'No data'
        $cb.Note | Should -Match '3 of 5'
    }

    It 'ignores other classes and groups whose unit or direction differ' {
        Set-Baseline -Baselines @((New-Group -Class 'intel-arrow-lake'), (New-Group -Unit 'score'))
        (Compare-BenchKitBaseline -Result (New-Result) | Where-Object Step -eq 'cb-multi').Verdict | Should -Be 'No data'
    }

    It 'falls back to the same step in another recipe, the biggest group first' {
        Set-Baseline -Baselines @((New-Group -Recipe 'standard' -N 6 -Median 2000), (New-Group -Recipe 'overnight' -N 9 -Median 1100 -P25 1000 -P75 1200))
        $cb = Compare-BenchKitBaseline -Result (New-Result) | Where-Object Step -eq 'cb-multi'
        $cb.Match | Should -Be 'Recipe overnight'
        $cb.Median | Should -Be 1100
        $cb.Note | Should -Match 'recipe overnight'
    }

    It 'notes a changed recipe' {
        Set-Baseline -Baselines @(New-Group)
        (Compare-BenchKitBaseline -Result (New-Result -Overridden $true) | Where-Object Step -eq 'cb-multi').Note | Should -Match 'recipe was changed'
    }

    It 'uses a fresh cache without downloading again' {
        Set-Baseline -Baselines @(New-Group)
        $null = Compare-BenchKitBaseline -Result (New-Result)
        Mock Invoke-BenchKitBaselineDownload -ModuleName BenchKit { throw 'should not be called' }
        $cb = Compare-BenchKitBaseline -Result (New-Result) | Where-Object Step -eq 'cb-multi'
        $cb.BaselineSource | Should -Be 'Cache'
        $cb.Median | Should -Be 1000
        Should -Invoke Invoke-BenchKitBaselineDownload -ModuleName BenchKit -Times 0 -Exactly
    }

    It 'falls back to the cached copy when the download fails' {
        Set-Baseline -Baselines @(New-Group)
        $null = Compare-BenchKitBaseline -Result (New-Result)
        Mock Invoke-BenchKitBaselineDownload -ModuleName BenchKit { throw 'The remote name could not be resolved' }
        $cb = Compare-BenchKitBaseline -Result (New-Result) -Refresh | Where-Object Step -eq 'cb-multi'
        $cb.BaselineSource | Should -Be 'StaleCache'
        $cb.Median | Should -Be 1000
        $cb.Verdict | Should -Be 'Better than typical'
    }

    It 'refreshes a cache older than a day' {
        Set-Baseline -Baselines @(New-Group)
        $null = Compare-BenchKitBaseline -Result (New-Result)
        $c = Get-Content -LiteralPath $cachePath -Raw | ConvertFrom-Json
        $c.fetchedAt = (Get-Date).ToUniversalTime().AddHours(-25).ToString('o')
        [IO.File]::WriteAllText($cachePath, ($c | ConvertTo-Json -Depth 8))
        Set-Baseline -Baselines @(New-Group -Median 1500 -P25 1400 -P75 1600)
        $cb = Compare-BenchKitBaseline -Result (New-Result) | Where-Object Step -eq 'cb-multi'
        $cb.BaselineSource | Should -Be 'Download'
        $cb.Median | Should -Be 1500
    }

    It 'says No data, with a warning and no exception, when offline with nothing cached' {
        Mock Invoke-BenchKitBaselineDownload -ModuleName BenchKit { throw 'Unable to connect to the remote server' }
        $warnings = @()
        $rows = @(Compare-BenchKitBaseline -Result (New-Result) -WarningVariable warnings -WarningAction SilentlyContinue)
        $rows.Count | Should -Be 2
        $rows[0].Verdict | Should -Be 'No data'
        $rows[0].BaselineSource | Should -Be 'None'
        $rows[0].Note | Should -Match 'Unable to connect'
        "$warnings" | Should -Match 'No baseline data'
    }

    It 'ignores a corrupt cache: downloads when it can, else No data' {
        New-Item -ItemType Directory -Path (Split-Path $cachePath) -Force | Out-Null
        [IO.File]::WriteAllText($cachePath, '{ this is not json')
        Mock Invoke-BenchKitBaselineDownload -ModuleName BenchKit { throw 'offline' }
        { Compare-BenchKitBaseline -Result (New-Result) -WarningAction SilentlyContinue } | Should -Not -Throw
        (Compare-BenchKitBaseline -Result (New-Result) -WarningAction SilentlyContinue)[0].Verdict | Should -Be 'No data'
        Mock Invoke-BenchKitBaselineDownload -ModuleName BenchKit { Get-Content -LiteralPath $fixture -Raw }
        Set-Baseline -Baselines @(New-Group)
        (Compare-BenchKitBaseline -Result (New-Result) | Where-Object Step -eq 'cb-multi').BaselineSource | Should -Be 'Download'
        (Get-Content -LiteralPath $cachePath -Raw | ConvertFrom-Json).data.baselines[0].median | Should -Be 1000
    }

    It 'rejects a download that is not baselines.json and keeps the cache' {
        Set-Baseline -Baselines @(New-Group)
        $null = Compare-BenchKitBaseline -Result (New-Result)
        Mock Invoke-BenchKitBaselineDownload -ModuleName BenchKit { '<html>captive portal</html>' }
        (Compare-BenchKitBaseline -Result (New-Result) -Refresh | Where-Object Step -eq 'cb-multi').BaselineSource | Should -Be 'StaleCache'
    }

    It 'never downloads with -Offline' {
        Mock Invoke-BenchKitBaselineDownload -ModuleName BenchKit { throw 'should not be called' }
        (Compare-BenchKitBaseline -Result (New-Result) -Offline -WarningAction SilentlyContinue)[0].Note | Should -Match 'offline'
        Should -Invoke Invoke-BenchKitBaselineDownload -ModuleName BenchKit -Times 0 -Exactly
    }

    It 'refuses plain http to anything but this PC' {
        InModuleScope BenchKit { { Invoke-BenchKitBaselineDownload -Uri 'http://example.com/baselines.json' } | Should -Throw '*https*' }
    }
}

Describe 'vs typical in reports' {
    BeforeEach { Mock Get-BenchKitRoot -ModuleName BenchKit { Join-Path (Get-PSDrive TestDrive).Root 'root' } }

    It 'adds the section to the HTML report only when there are rows' {
        $env:BENCHKIT_BASELINES_URL = $fixtureUrl
        Set-Baseline -Baselines @(New-Group)
        InModuleScope BenchKit -Parameters @{ R = (New-Result) } {
            param($R)
            $extra = @{ benchkitVersion = '2.0.0'; startedAt = '2026-12-13T10:00:00Z'; endedAt = '2026-12-13T10:10:00Z'; reasons = @(); hardware = $null; sensors = $null; whea = $null; tweaks = @(); notes = '' }
            foreach ($k in $extra.Keys) { $R | Add-Member -NotePropertyName $k -NotePropertyValue $extra[$k] }
            foreach ($s in $R.steps) { $s | Add-Member -NotePropertyName durationSec -NotePropertyValue 1; $s | Add-Member -NotePropertyName message -NotePropertyValue '' }
            $rows = @(Compare-BenchKitBaseline -Result $R)
            $with = ConvertTo-BenchKitHtml -Result $R -Comparison $rows
            $with | Should -Match 'Your score vs typical'
            $with | Should -Match 'Better than typical'
            $with | Should -Match '\+20\.0%'
            ConvertTo-BenchKitHtml -Result $R | Should -Not -Match 'vs typical'
        }
    }

    It 'Get-BenchKitReportBaseline never throws' {
        InModuleScope BenchKit {
            Mock Compare-BenchKitBaseline { throw 'boom' }
            @(Get-BenchKitReportBaseline -Result ([pscustomobject]@{ steps = @() })).Count | Should -Be 0
        }
    }
}

Describe 'GUI vs typical' {
    It 'fills the grid and the status line' {
        InModuleScope BenchKit {
            Initialize-BenchKitGuiState
            $row = [pscustomobject]@{ Step = 'cb-multi'; Value = 1200; Unit = 'pts'; Median = 1000; P25 = 900; P75 = 1100; DiffPct = 20; Band = 'Top 25%'; Verdict = 'Better than typical'; Samples = 12; Note = ''; Class = 'amd-zen5'; BaselineSource = 'Cache'; BaselineDate = '2026-12-13 21:30 UTC' }
            $none = [pscustomobject]@{ Step = 'yc-bench'; Value = 50; Unit = 's'; Median = $null; P25 = $null; P75 = $null; DiffPct = $null; Band = $null; Verdict = 'No data'; Samples = $null; Note = 'x'; Class = 'amd-zen5'; BaselineSource = 'Cache'; BaselineDate = '2026-12-13 21:30 UTC' }
            $script:BenchKitGui.Controls['TypicalText'] = [pscustomobject]@{ Text = '' }
            Import-BenchKitGuiTypical -Row @($row, $none) -Failure $null
            $script:BenchKitGui.Tables.Typical.Rows.Count | Should -Be 2
            $script:BenchKitGui.Tables.Typical.Rows[0]['Range'] | Should -Be '900 to 1100'
            $script:BenchKitGui.Tables.Typical.Rows[0]['Value'] | Should -Be '1200 pts'
            $script:BenchKitGui.Controls['TypicalText'].Text | Should -Match '1 of 2 scores have a baseline for class amd-zen5'
            Import-BenchKitGuiTypical -Row @() -Failure $null
            $script:BenchKitGui.Controls['TypicalText'].Text | Should -Match 'no scores'
        }
    }

    It 'looks up off the UI thread and keeps only the newest pick' {
        # The runspace imports the real module (real root), so point it at a file that does not exist: no cache is written.
        $env:BENCHKIT_BASELINES_URL = ([Uri](Join-Path $TestDrive 'missing.json')).AbsoluteUri
        $path = Join-Path $TestDrive 'r.json'
        [IO.File]::WriteAllText($path, ((New-Result) | ConvertTo-Json -Depth 6))
        InModuleScope BenchKit -Parameters @{ P = $path } {
            param($P)
            Initialize-BenchKitGuiState
            $script:BenchKitGui.Controls['TypicalText'] = [pscustomobject]@{ Text = '' }
            Request-BenchKitGuiTypical -Path $P
            $script:BenchKitGui.Typical | Should -Not -BeNullOrEmpty
            $script:BenchKitGui.Controls['TypicalText'].Text | Should -Match 'Loading'
            Request-BenchKitGuiTypical -Path $P -Refresh
            $script:BenchKitGui.TypicalNext.Refresh | Should -BeTrue
            $watch = [Diagnostics.Stopwatch]::StartNew()
            while (($script:BenchKitGui.Typical -or $script:BenchKitGui.TypicalNext) -and $watch.Elapsed.TotalSeconds -lt 60) { Sync-BenchKitGuiTypical; Start-Sleep -Milliseconds 50 }
            $script:BenchKitGui.Typical | Should -BeNullOrEmpty
            $script:BenchKitGui.Tables.Typical.Rows.Count | Should -Be 2
            $script:BenchKitGui.Tables.Typical.Rows[0]['Verdict'] | Should -Be 'No data'
            $script:BenchKitGui.Controls['TypicalText'].Text | Should -Match 'no baseline data'
        }
    }
}

Describe 'Shipped baselines config' {
    It 'points at the public dataset on GitHub Pages over https' {
        $cfg = Get-Content -LiteralPath (Join-Path $repoRoot 'data/config.json') -Raw | ConvertFrom-Json
        $cfg.share.baselinesUrl | Should -Be 'https://jhawk2k26.github.io/BenchKit/baselines.json'
        $cfg.share.baselinesTimeoutSec | Should -BeLessOrEqual 10
    }
}
