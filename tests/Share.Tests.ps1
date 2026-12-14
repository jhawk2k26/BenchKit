#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Share client. The sanitizer and outcomes are tested with a mocked POST; the real HTTP
# path is tested against tests/ShareMock.ps1, a TCP server on 127.0.0.1 in this process.
# The repo root is a TestDrive copy, so state/, outbox/ and results/ never touch the real ones.

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester block scoping')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'InModuleScope parameters are used inside Should -Throw script blocks')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers only write to TestDrive')]
param()

BeforeAll {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $repoRoot 'src/BenchKit/BenchKit.psd1') -Force
    # Reports would download the public baselines; tests never reach the network (tests/Typical.Tests.ps1 covers it).
    Mock Get-BenchKitReportBaseline -ModuleName BenchKit { @() }
    $savedBaselinesUrl = $env:BENCHKIT_BASELINES_URL
    $env:BENCHKIT_BASELINES_URL = 'file:///benchkit-tests-no-baselines.json'
    . (Join-Path $PSScriptRoot 'ShareMock.ps1')
    $sandbox = Join-Path $TestDrive 'root'
    New-Item -ItemType Directory -Path (Join-Path $sandbox 'results') -Force | Out-Null
    Copy-Item -Path (Join-Path $repoRoot 'data') -Destination $sandbox -Recurse
    # The shipped config points at the live Worker; these tests must never reach it, and
    # several check what happens with no submit URL, so the sandbox starts with none.
    $sandboxConfig = Join-Path $sandbox 'data/config.json'
    $cfg = Get-Content -LiteralPath $sandboxConfig -Raw | ConvertFrom-Json
    $cfg.share.submitUrl = ''
    [IO.File]::WriteAllText($sandboxConfig, ($cfg | ConvertTo-Json -Depth 5))
    $savedUrl = $env:BENCHKIT_SHARE_URL
    $env:BENCHKIT_SHARE_URL = $null
    $url = 'https://submit.example.test/v1/results'

    # A result with every kind of thing that must not leave the PC.
    function New-TestResult {
        param([string]$Stamp = '20261213-061109', [string]$Status = 'Pass', [object]$Extra = @{})
        $r = [ordered]@{
            schemaVersion = 1; benchkitVersion = '2.0.0'; startedAt = '2026-12-13T11:11:09.2179556Z'; endedAt = '2026-12-13T11:23:18.4075550Z'
            status = $Status; reasons = @('cb-multi: C:\Users\secretuser\AppData\Local\Temp\x.log missing')
            recipe = [pscustomobject]@{ id = 'quick'; name = 'Quick'; overridden = $false }
            class = [pscustomobject]@{ id = 'intel-raptor-lake'; name = 'Intel Core 13th/14th Gen (desktop)' }
            hardware = [pscustomobject]@{
                CpuName = '13th Gen Intel(R) Core(TM) i9-13900K'; CpuVendor = 'Intel'; Cores = 24; Threads = 32; PCores = 8; ECores = 16; Hybrid = $true; CacheDomains = 1
                X3D = 'none'; FormFactor = 'desktop'; GpuName = 'NVIDIA GeForce RTX 5080'; GpuVendor = 'NVIDIA'; GpuGeneration = 'Blackwell'
                SerialNumber = 'SN-SECRET-123'; Gpus = @([pscustomobject]@{ Name = 'NVIDIA GeForce RTX 5080'; Vendor = 'NVIDIA'; Generation = 'Blackwell'; PnpId = 'PCI\VEN_10DE' })
            }
            steps = @(
                [pscustomobject]@{ id = 'idle'; name = 'Idle'; kind = 'idle'; tool = $null; settings = [pscustomobject]@{ durationSec = 30 }; status = 'Pass'; score = $null; exitCode = $null; durationSec = 30.1; message = ''; peakCpuTempC = 35; peakGpuTempC = 30 },
                [pscustomobject]@{ id = 'cb-multi'; name = 'Cinebench'; kind = 'cinebench'; tool = 'cinebench'; settings = [pscustomobject]@{ test = 'multi'; minDurationSec = 1; logFile = 'D:\bench\cb.log'; scenes = @('a', 'b') }; status = 'Pass'; score = [pscustomobject]@{ value = 8486.84; unit = 'pts'; higherIsBetter = $true }; exitCode = 0; durationSec = 162.4; message = 'see \\nas\share\log'; peakCpuTempC = 77; peakGpuTempC = 44 }
            )
            sensors = [pscustomobject]@{ source = 'LibreHardwareMonitor'; samples = 107; peakCpuTempC = 79; peakGpuTempC = 44; gpu = [pscustomobject]@{ peakCoreTempC = 31.2; peakHotSpotC = $null; peakMemoryTempC = 44; peakPowerW = 50.5; peakCoreClockMHz = 2760; peakLoadPct = 1 }; minPerfLimitPct = 100; warnings = @('LHM at C:\tools\lhm') }
            whea = [pscustomobject]@{ readable = $true; count = 1; events = @([pscustomobject]@{ message = 'Machine Check on host DESKTOP-SECRET 192.168.1.20' }) }
            tweaks = @([pscustomobject]@{ id = 'no-sleep-during-run'; status = 'AlreadySet'; message = '' }, [pscustomobject]@{ id = 'no-display-off-during-run'; status = 'Applied'; message = 'AC 900s -> AC 0s' })
            background = [pscustomobject]@{ closed = @('CorpVPN Client', 'OneDrive'); notClosed = @(); cameBack = @(); stillClosed = @(); loadBefore = [pscustomobject]@{ cpuPct = 3.2; ramMB = 4100 }; loadAfter = [pscustomobject]@{ cpuPct = 1.1; ramMB = 3000 } }
            notes = 'secret note: my email is me@example.com'
        }
        foreach ($k in $Extra.Keys) { $r[$k] = $Extra[$k] }
        $path = Join-Path $sandbox "results/$Stamp.json"
        [IO.File]::WriteAllText($path, ([pscustomobject]$r | ConvertTo-Json -Depth 8))
        $path
    }
    function Reset-ShareState {
        foreach ($d in 'state', 'outbox') { Remove-Item -LiteralPath (Join-Path $sandbox $d) -Recurse -Force -ErrorAction SilentlyContinue }
    }

    # A mock in the root BeforeAll holds for every test in the file (Pester 5 has no root BeforeEach).
    Mock Get-BenchKitRoot -ModuleName BenchKit { Join-Path (Get-PSDrive TestDrive).Root 'root' }
}

AfterAll {
    $env:BENCHKIT_SHARE_URL = $savedUrl
    $env:BENCHKIT_BASELINES_URL = $savedBaselinesUrl
    Remove-Module BenchKit -ErrorAction SilentlyContinue
}

Describe 'Share JSON (sanitizer)' {
    BeforeAll { $resultPath = New-TestResult }

    It 'keeps hardware model names, scores, statuses and peaks' {
        $o = ConvertTo-BenchKitShare -Path $resultPath -AsObject
        $o.shareSchemaVersion | Should -Be 1
        $o.hardware.cpuName | Should -Be '13th Gen Intel(R) Core(TM) i9-13900K'
        $o.hardware.gpus[0].name | Should -Be 'NVIDIA GeForce RTX 5080'
        $o.class.id | Should -Be 'intel-raptor-lake'
        ($o.steps | Where-Object id -eq 'cb-multi').score.value | Should -Be 8486.84
        $o.sensors.gpu.peakPowerW | Should -Be 50.5
        $o.whea.count | Should -Be 1
        $o.tweaks | Should -Be @('no-display-off-during-run')
        $o.background.closedCount | Should -Be 2
        $o.runDate | Should -Be '2026-12-13'
        $o.submissionId | Should -Match '^[0-9a-f]{32}$'
    }

    It 'leaves out notes, messages, reasons, paths, serials, event text, app names and the time of day' {
        $json = ConvertTo-BenchKitShare -Path $resultPath
        # Case-sensitive: the recipe id 'quick' is shared, its display name 'Quick' is not.
        foreach ($bad in 'secret', 'SN-SECRET', 'example.com', 'Users', 'bench\\', 'nas', 'DESKTOP-', '192.168', 'CorpVPN', 'OneDrive', 'PCI', 'LHM at', '11:11', 'Quick', 'notes', 'message', 'reasons', 'warnings', 'samples', 'logFile', 'exitCode') {
            $json | Should -Not -MatchExactly ([regex]::Escape($bad)) -Because "'$bad' must not be shared"
        }
        $o = $json | ConvertFrom-Json
        @($o.PSObject.Properties.Name) | Should -Be @('shareSchemaVersion', 'submissionId', 'benchkitVersion', 'runDate', 'status', 'recipe', 'class', 'hardware', 'steps', 'sensors', 'whea', 'tweaks', 'background')
        @($o.hardware.PSObject.Properties.Name) | Should -Not -Contain 'SerialNumber'
        ($o.steps | Where-Object id -eq 'cb-multi').settings.scenes | Should -Be @('a', 'b')
    }

    It 'gives the same id for the same result, whatever form the start time is in' {
        InModuleScope BenchKit -Parameters @{ P = $resultPath } {
            param($P)
            $a = Get-BenchKitResult -Path $P
            $b = Get-BenchKitResult -Path $P
            $b.startedAt = [datetime]::Parse('2026-12-13T11:11:09.2179556Z', [cultureinfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
            Get-BenchKitShareId -Result $b | Should -Be (Get-BenchKitShareId -Result $a)
            $c = Get-BenchKitResult -Path $P
            $c.startedAt = '2026-12-13T11:11:10.0000000Z'
            Get-BenchKitShareId -Result $c | Should -Not -Be (Get-BenchKitShareId -Result $a)
        }
    }

    It 'matches schema/share.schema.json' -Skip:($PSVersionTable.PSVersion.Major -lt 7) {
        $json = ConvertTo-BenchKitShare -Path $resultPath
        Test-Json -Json $json -SchemaFile (Join-Path $repoRoot 'schema/share.schema.json') | Should -BeTrue
    }

    It 'refuses text that looks like it holds <What>' -ForEach @(
        @{ What = 'a path'; Text = '{"a":"C:\\Users\\x"}' }
        @{ What = 'a UNC path'; Text = '{"a":"\\\\nas\\share"}' }
        @{ What = 'an IP address'; Text = '{"a":"10.0.0.12"}' }
        @{ What = 'a MAC address'; Text = '{"a":"00-1A-2B-3C-4D-5E"}' }
        @{ What = 'an e-mail address'; Text = '{"a":"x@y.com"}' }
        @{ What = 'a product key'; Text = '{"a":"ABCDE-12345-ABCDE-12345-ABCDE"}' }
        @{ What = 'non-ASCII'; Text = "{`"a`":`"caf$([char]0xE9)`"}" }
    ) {
        InModuleScope BenchKit -Parameters @{ T = $Text } { param($T) { Test-BenchKitShareClean -Json $T } | Should -Throw '*Nothing was sent*' }
    }

    It 'refuses the user name, the PC name and oversized text' {
        InModuleScope BenchKit {
            $saved = $env:USERNAME
            try {
                $env:USERNAME = 'zorblax'
                { Test-BenchKitShareClean -Json '{"a":"Zorblax"}' } | Should -Throw '*user name*'
                { Test-BenchKitShareClean -Json '{"a":"zorblaxian"}' } | Should -Not -Throw
            }
            finally { $env:USERNAME = $saved }
            { Test-BenchKitShareClean -Json ('{"a":"' + ('x' * 200) + '"}') -MaxBytes 100 } | Should -Throw '*over 100 bytes*'
        }
    }

    It 'passes versions, scores and dates' {
        InModuleScope BenchKit { { Test-BenchKitShareClean -Json '{"v":"2.0.0","s":8486.84,"d":"2026-12-13","b":"4.5.0","c":"13th Gen Intel(R) Core(TM) i9-13900K"}' } | Should -Not -Throw }
    }
}

Describe 'Send-BenchKitResult (mocked POST)' {
    BeforeEach {
        Reset-ShareState
        $resultPath = New-TestResult
        Mock Invoke-BenchKitSharePost -ModuleName BenchKit { [pscustomobject]@{ StatusCode = 201; Body = '{"status":"pending"}'; Error = $null } }
    }

    It 'refuses to send without a submit URL, or to a plain http address that is not this PC' {
        { Send-BenchKitResult -Path $resultPath -Confirm:$false } | Should -Throw '*not live yet*'
        { Send-BenchKitResult -Path $resultPath -Endpoint 'http://example.com/x' -Confirm:$false } | Should -Throw '*https*'
        { Send-BenchKitResult -Path $resultPath -Endpoint 'https://u:p@example.com/x' -Confirm:$false } | Should -Throw '*password*'
        Should -Invoke Invoke-BenchKitSharePost -ModuleName BenchKit -Times 0 -Exactly
    }

    It 'sends exactly the JSON ConvertTo-BenchKitShare shows, logs it and skips it the next time' {
        $expected = ConvertTo-BenchKitShare -Path $resultPath
        $r = Send-BenchKitResult -Path $resultPath -Endpoint $url -Confirm:$false
        $r.Status | Should -Be 'Sent'
        Should -Invoke Invoke-BenchKitSharePost -ModuleName BenchKit -Times 1 -Exactly -ParameterFilter { $Json -ceq $expected -and $Uri -eq $url }
        (Send-BenchKitResult -Path $resultPath -Endpoint $url -Confirm:$false).Status | Should -Be 'Skipped'
        (Send-BenchKitResult -Path $resultPath -Endpoint $url -Force -Confirm:$false).Status | Should -Be 'Sent'
        Test-Path (Join-Path $sandbox 'outbox') | Should -BeFalse
    }

    It 'takes the URL from BENCHKIT_SHARE_URL' {
        $env:BENCHKIT_SHARE_URL = 'http://127.0.0.1:9/x'
        try { (Send-BenchKitResult -Path $resultPath -Confirm:$false).Status | Should -Be 'Sent' }
        finally { $env:BENCHKIT_SHARE_URL = $null }
        Should -Invoke Invoke-BenchKitSharePost -ModuleName BenchKit -Times 1 -Exactly -ParameterFilter { $Uri -eq 'http://127.0.0.1:9/x' }
    }

    It 'keeps it in the outbox when the server says <Code>' -ForEach @(@{ Code = 0 }, @{ Code = 429 }, @{ Code = 503 }) {
        Mock Invoke-BenchKitSharePost -ModuleName BenchKit { [pscustomobject]@{ StatusCode = $Code; Body = ''; Error = 'no route' } }
        $r = Send-BenchKitResult -Path $resultPath -Endpoint $url -Confirm:$false
        $r.Status | Should -Be 'Queued'
        $file = Join-Path $sandbox "outbox/$($r.Id).json"
        [IO.File]::ReadAllText($file) | Should -BeExactly (ConvertTo-BenchKitShare -Path $resultPath)
        (Send-BenchKitResult -Path $resultPath -Endpoint $url -Confirm:$false).Message | Should -Match 'outbox'
    }

    It 'drops it, with the server''s reason, when the server rejects it' {
        Mock Invoke-BenchKitSharePost -ModuleName BenchKit { [pscustomobject]@{ StatusCode = 422; Body = '{"error":"schema: steps missing"}'; Error = 'x' } }
        $r = Send-BenchKitResult -Path $resultPath -Endpoint $url -Confirm:$false
        $r.Status | Should -Be 'Rejected'
        $r.Message | Should -Match 'steps missing'
        Test-Path (Join-Path $sandbox 'outbox') | Should -BeFalse
    }

    It 'counts 409 as already shared' {
        Mock Invoke-BenchKitSharePost -ModuleName BenchKit { [pscustomobject]@{ StatusCode = 409; Body = ''; Error = 'x' } }
        (Send-BenchKitResult -Path $resultPath -Endpoint $url -Confirm:$false).Status | Should -Be 'Duplicate'
        (Send-BenchKitResult -Path $resultPath -Endpoint $url -Confirm:$false).Status | Should -Be 'Skipped'
    }

    It 'sends nothing for -WhatIf or an aborted run' {
        (Send-BenchKitResult -Path $resultPath -Endpoint $url -WhatIf).Status | Should -Be 'WhatIf'
        $aborted = New-TestResult -Stamp '20261213-070000' -Status 'Aborted'
        (Send-BenchKitResult -Path $aborted -Endpoint $url -Confirm:$false).Status | Should -Be 'Skipped'
        Should -Invoke Invoke-BenchKitSharePost -ModuleName BenchKit -Times 0 -Exactly
    }
}

Describe 'Send-BenchKitOutbox (mocked POST)' {
    BeforeEach {
        Reset-ShareState
        $paths = @((New-TestResult -Stamp '20261213-080000' -Extra @{ startedAt = '2026-12-13T08:00:00Z' }), (New-TestResult -Stamp '20261213-090000' -Extra @{ startedAt = '2026-12-13T09:00:00Z' }))
        Mock Invoke-BenchKitSharePost -ModuleName BenchKit { [pscustomobject]@{ StatusCode = 0; Body = ''; Error = 'offline' } }
        $ids = foreach ($p in $paths) { (Send-BenchKitResult -Path $p -Endpoint $url -Confirm:$false).Id }
        $files = foreach ($i in $ids) { Join-Path $sandbox "outbox/$i.json" }
        [IO.File]::SetLastWriteTimeUtc($files[0], (Get-Date).ToUniversalTime().AddHours(-2))
    }

    It 'stops at the first one the server cannot be reached for' {
        $r = @(Send-BenchKitOutbox -Endpoint $url -Confirm:$false)
        $r.Status | Should -Be @('Queued', 'Queued')
        $r[1].Message | Should -Match 'Not tried'
    }

    It 'sends them oldest first and empties the outbox' {
        Mock Invoke-BenchKitSharePost -ModuleName BenchKit { [pscustomobject]@{ StatusCode = 202; Body = ''; Error = $null } }
        $r = @(Send-BenchKitOutbox -Endpoint $url -Confirm:$false)
        $r.Id | Should -Be $ids
        $r.Status | Should -Be @('Sent', 'Sent')
        @(Get-ChildItem (Join-Path $sandbox 'outbox') -File).Count | Should -Be 0
        (Send-BenchKitResult -Path $paths[0] -Endpoint $url -Confirm:$false).Status | Should -Be 'Skipped'
    }

    It 'drops ones older than outboxMaxAgeDays, and lists without sending for -WhatIf' {
        [IO.File]::SetLastWriteTimeUtc($files[0], (Get-Date).ToUniversalTime().AddDays(-40))
        @(Send-BenchKitOutbox -Endpoint $url -WhatIf).Status | Should -Be @('WhatIf')
        Test-Path $files[0] | Should -BeTrue
        Mock Invoke-BenchKitSharePost -ModuleName BenchKit { [pscustomobject]@{ StatusCode = 201; Body = ''; Error = $null } }
        @(Send-BenchKitOutbox -Endpoint $url -Confirm:$false).Status | Should -Be @('Dropped', 'Sent')
    }

    It 'warns and sends nothing without a submit URL' {
        Send-BenchKitOutbox -Confirm:$false -WarningVariable w -WarningAction SilentlyContinue | Should -BeNullOrEmpty
        "$w" | Should -Match '2 result'
    }
}

Describe 'Share question after a run' {
    BeforeEach {
        Reset-ShareState
        $resultPath = New-TestResult
        $env:BENCHKIT_SHARE_URL = $url
        Mock Test-BenchKitInteractive -ModuleName BenchKit { $true }
        Mock Send-BenchKitResult -ModuleName BenchKit { [pscustomobject]@{ Status = 'Sent'; Message = 'ok' } }
    }
    AfterEach { $env:BENCHKIT_SHARE_URL = $null }

    It 'shows the JSON, and sends only on Share' {
        Mock Read-BenchKitShareChoice -ModuleName BenchKit { 'NotNow' }
        InModuleScope BenchKit -Parameters @{ P = $resultPath } { param($P) Request-BenchKitRunShare -Result (Get-BenchKitResult -Path $P) }
        Should -Invoke Send-BenchKitResult -ModuleName BenchKit -Times 0 -Exactly
        Should -Invoke Read-BenchKitShareChoice -ModuleName BenchKit -Times 1 -Exactly -ParameterFilter { $Json -match '"submissionId"' -and $Endpoint -eq $url }
        Mock Read-BenchKitShareChoice -ModuleName BenchKit { 'Share' }
        InModuleScope BenchKit -Parameters @{ P = $resultPath } { param($P) Request-BenchKitRunShare -Result (Get-BenchKitResult -Path $P) }
        Should -Invoke Send-BenchKitResult -ModuleName BenchKit -Times 1 -Exactly -ParameterFilter { $Path -eq $resultPath }
    }

    It 'stops asking after Never ask' {
        Mock Read-BenchKitShareChoice -ModuleName BenchKit { 'Never' }
        InModuleScope BenchKit -Parameters @{ P = $resultPath } {
            param($P)
            Request-BenchKitRunShare -Result (Get-BenchKitResult -Path $P)
            (Read-BenchKitShareState).askAfterRun | Should -BeFalse
            Request-BenchKitRunShare -Result (Get-BenchKitResult -Path $P)
        }
        Should -Invoke Read-BenchKitShareChoice -ModuleName BenchKit -Times 1 -Exactly
    }

    It 'does not ask when <Why>' -ForEach @(
        @{ Why = 'nobody can answer'; Interactive = $false; Url = 'https://x.test/'; Status = 'Pass'; Share = 'Ask' }
        @{ Why = 'no submit URL is set'; Interactive = $true; Url = $null; Status = 'Pass'; Share = 'Ask' }
        @{ Why = 'the run was aborted'; Interactive = $true; Url = 'https://x.test/'; Status = 'Aborted'; Share = 'Ask' }
        @{ Why = '-Share Never'; Interactive = $true; Url = 'https://x.test/'; Status = 'Pass'; Share = 'Never' }
    ) {
        $env:BENCHKIT_SHARE_URL = $Url
        Mock Test-BenchKitInteractive -ModuleName BenchKit { $Interactive }
        Mock Read-BenchKitShareChoice -ModuleName BenchKit { 'Share' }
        $p = New-TestResult -Status $Status
        InModuleScope BenchKit -Parameters @{ P = $p; S = $Share } { param($P, $S) Request-BenchKitRunShare -Result (Get-BenchKitResult -Path $P) -Share $S }
        Should -Invoke Read-BenchKitShareChoice -ModuleName BenchKit -Times 0 -Exactly
    }

    It 'is wired into Invoke-BenchKitRun, and the GUI run asks on its own instead' {
        (Get-Command Invoke-BenchKitRun).Parameters['Share'].Attributes.ValidValues | Should -Be @('Ask', 'Never')
        InModuleScope BenchKit { Get-BenchKitGuiScript -Name Run | Should -Match '-Share Never' }
    }
}

Describe 'Share over real HTTP (local mock server)' {
    BeforeEach {
        Reset-ShareState
        $resultPath = New-TestResult
        $log = Join-Path $TestDrive "mock-$([guid]::NewGuid().ToString('n')).jsonl"
    }

    It 'POSTs the exact JSON as application/json with a BenchKit user agent' {
        $mock = Start-BenchKitShareMock -Status 201 -LogPath $log
        try {
            $r = Send-BenchKitResult -Path $resultPath -Endpoint $mock.Url -Confirm:$false
            $r.Status | Should -Be 'Sent' -Because $r.Message
        }
        finally { Stop-BenchKitShareMock -Mock $mock }
        $got = @(Get-BenchKitShareMockLog -Mock $mock)
        $got.Count | Should -Be 1
        $got[0].method | Should -Be 'POST'
        $got[0].path | Should -Be '/v1/results'
        $got[0].contentType | Should -Match '^application/json'
        $got[0].userAgent | Should -Match '^BenchKit/2'
        $got[0].body | Should -BeExactly (ConvertTo-BenchKitShare -Path $resultPath)
    }

    It 'queues on 503, then the outbox sends the same bytes on 201' {
        $mock = Start-BenchKitShareMock -Status 503, 201 -LogPath $log
        try {
            (Send-BenchKitResult -Path $resultPath -Endpoint $mock.Url -Confirm:$false).Status | Should -Be 'Queued'
            (Send-BenchKitOutbox -Endpoint $mock.Url -Confirm:$false).Status | Should -Be 'Sent'
        }
        finally { Stop-BenchKitShareMock -Mock $mock }
        $got = @(Get-BenchKitShareMockLog -Mock $mock)
        $got.Count | Should -Be 2
        $got[1].body | Should -BeExactly $got[0].body
        @(Get-ChildItem (Join-Path $sandbox 'outbox') -File).Count | Should -Be 0
    }

    It 'reports the server''s reason for a 400 and keeps nothing' {
        $mock = Start-BenchKitShareMock -Status 400 -LogPath $log
        try { $r = Send-BenchKitResult -Path $resultPath -Endpoint $mock.Url -Confirm:$false }
        finally { Stop-BenchKitShareMock -Mock $mock }
        $r.Status | Should -Be 'Rejected'
        $r.Message | Should -Match 'mock says 400'
    }

    It 'queues when nothing listens' {
        $mock = Start-BenchKitShareMock -Status 201 -LogPath $log
        $deadUrl = $mock.Url
        Stop-BenchKitShareMock -Mock $mock
        $r = Send-BenchKitResult -Path $resultPath -Endpoint $deadUrl -Confirm:$false
        $r.Status | Should -Be 'Queued'
        $r.Message | Should -Match 'No answer'
    }
}

Describe 'GUI Share tab' {
    BeforeEach {
        Reset-ShareState
        $resultPath = New-TestResult
        InModuleScope BenchKit {
            Initialize-BenchKitGuiState
            Mock Invoke-BenchKitGuiJob { $true }
        }
    }
    AfterEach {
        $env:BENCHKIT_SHARE_URL = $null
        InModuleScope BenchKit { $script:BenchKitGui = $null }
    }

    It 'says to pick a run when none is picked, and sends nothing' {
        InModuleScope BenchKit {
            Mock Show-BenchKitGuiConfirm { $true }
            Invoke-BenchKitGuiShare -Action Send
            Should -Invoke Invoke-BenchKitGuiJob -Times 0 -Exactly
            $script:BenchKitGui.Log[-1] | Should -Match 'Report tab'
        }
    }

    It 'tells you sharing is not live when no URL is set, without asking' {
        InModuleScope BenchKit -Parameters @{ P = $resultPath } {
            param($P)
            Mock Show-BenchKitGuiConfirm { throw 'must not ask' }
            Update-BenchKitGuiShare -Path $P
            Invoke-BenchKitGuiShare -Action Send
            Should -Invoke Invoke-BenchKitGuiJob -Times 0 -Exactly
            $script:BenchKitGui.Log[-1] | Should -Match 'not live yet'
        }
    }

    It 'asks once more, and sends that run only on yes' {
        $env:BENCHKIT_SHARE_URL = $url
        InModuleScope BenchKit -Parameters @{ P = $resultPath; U = $url } {
            param($P, $U)
            Update-BenchKitGuiShare -Path $P
            $script:BenchKitGui.Share.Json | Should -BeExactly (ConvertTo-BenchKitShare -Path $P)
            Mock Show-BenchKitGuiConfirm { $false }
            Invoke-BenchKitGuiShare -Action Send
            Should -Invoke Invoke-BenchKitGuiJob -Times 0 -Exactly
            Mock Show-BenchKitGuiConfirm { $true }
            Invoke-BenchKitGuiShare -Action Send
            # One question per press: the "no" press and the "yes" press.
            Should -Invoke Show-BenchKitGuiConfirm -Times 2 -Exactly -ParameterFilter { $Message -match [regex]::Escape($U) -and $Message -match 'public dataset' }
            Should -Invoke Invoke-BenchKitGuiJob -Times 1 -Exactly -ParameterFilter { $Arguments.Path -eq $P -and $Script -match 'Send-BenchKitResult' }
        }
    }

    It 'offers to share after a run only while the setting is on, and never for an aborted run' {
        $aborted = New-TestResult -Stamp '20261213-070000' -Status 'Aborted'
        InModuleScope BenchKit -Parameters @{ P = $resultPath; A = $aborted } {
            param($P, $A)
            $panel = [pscustomobject]@{ Visibility = 'Collapsed' }
            $script:BenchKitGui.Controls['SharePromptPanel'] = $panel
            Invoke-BenchKitGuiShare -Action Offer -Path $A
            $panel.Visibility | Should -Be 'Collapsed'
            Invoke-BenchKitGuiShare -Action Offer -Path $P
            $panel.Visibility | Should -Be 'Visible'
            $panel.Visibility = 'Collapsed'
            Set-BenchKitShareAsk -Ask $false -Confirm:$false
            Invoke-BenchKitGuiShare -Action Offer -Path $P
            $panel.Visibility | Should -Be 'Collapsed'
        }
    }
}

Describe 'Shipped share config' {
    It 'points at the deployed Worker over https' {
        $cfg = Get-Content -LiteralPath (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'data/config.json') -Raw | ConvertFrom-Json
        $cfg.share.submitUrl | Should -Match '^https://[a-z0-9.-]+/v1/results$'
    }
}
