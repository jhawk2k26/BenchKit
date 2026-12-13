#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester block scoping')]
param()

BeforeDiscovery {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $toolCases = (Get-Content -LiteralPath (Join-Path $repoRoot 'data/tools.json') -Raw | ConvertFrom-Json).tools |
        ForEach-Object { @{ Tool = $_; Id = $_.id } }
}

BeforeAll {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $repoRoot 'src/BenchKit/BenchKit.psd1') -Force

    # Sandbox root: a copy of data/ under TestDrive, so nothing touches the real tools/ folder.
    $sandbox = Join-Path $TestDrive 'root'
    New-Item -ItemType Directory -Path $sandbox | Out-Null
    Copy-Item -Path (Join-Path $repoRoot 'data') -Destination $sandbox -Recurse
    Mock Get-BenchKitRoot -ModuleName BenchKit { Join-Path (Get-PSDrive TestDrive).Root 'root' }
}

AfterAll { Remove-Module BenchKit -ErrorAction SilentlyContinue }

Describe 'tools.json' {
    It '<Id> has the fields its source needs' -ForEach $toolCases {
        foreach ($field in 'id', 'name', 'category', 'source', 'recommended', 'automatable', 'license', 'commercialUse') {
            $Tool.PSObject.Properties.Name | Should -Contain $field
        }
        $Tool.source | Should -BeIn 'winget', 'url', 'detect'
        $Tool.commercialUse | Should -BeIn $true, $false, 'ask', 'unverified'
        switch ($Tool.source) {
            'winget' { $Tool.wingetId | Should -Match '^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$' }
            'url' {
                $Tool.url | Should -Match '^https://'
                $Tool.archive | Should -Be 'zip'
                $Tool.exe | Should -Match '\.exe$'
                $Tool.sizeMB | Should -BeGreaterThan 0
            }
            'detect' { { [regex]::new($Tool.detectName) } | Should -Not -Throw }
        }
    }

    It 'has unique ids' {
        $ids = @((Get-Content -LiteralPath (Join-Path $repoRoot 'data/tools.json') -Raw | ConvertFrom-Json).tools.id)
        $ids.Count | Should -BeGreaterThan 0
        @($ids | Select-Object -Unique).Count | Should -Be $ids.Count
    }

    It 'commits no third-party binaries (rule 2)' {
        $bad = Get-ChildItem -Path $repoRoot -Recurse -File -Include '*.exe', '*.zip', '*.msi', '*.dll' -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -notmatch '[\\/](\.git|tools)[\\/]' }
        $bad | Should -BeNullOrEmpty
    }
}

Describe 'Detection' {
    It 'maps winget list exit codes to installed, missing and unknown' {
        InModuleScope BenchKit {
            $tool = [pscustomobject]@{ id = 'x'; source = 'winget'; wingetId = 'A.B' }
            Mock Invoke-BenchKitWinget { [pscustomobject]@{ ExitCode = 0; Output = '' } }
            (Test-BenchKitToolInstalled -Tool $tool).Installed | Should -BeTrue
            Mock Invoke-BenchKitWinget { [pscustomobject]@{ ExitCode = -1978335212; Output = '' } }
            (Test-BenchKitToolInstalled -Tool $tool).Installed | Should -BeFalse
            Mock Invoke-BenchKitWinget { [pscustomobject]@{ ExitCode = 5; Output = '' } }
            (Test-BenchKitToolInstalled -Tool $tool).Installed | Should -BeNullOrEmpty
        }
    }

    It 'finds a url tool by its exe under tools/<id>' {
        $dir = Join-Path $TestDrive 'root/tools/fake/sub'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'fake.exe') -Value 'x'
        $r = InModuleScope BenchKit { Test-BenchKitToolInstalled -Tool ([pscustomobject]@{ id = 'fake'; source = 'url'; exe = 'fake.exe' }) }
        $r.Installed | Should -BeTrue
        $r.Path | Should -Match 'fake\.exe$'
    }

    It 'finds a detect tool by uninstall DisplayName' {
        InModuleScope BenchKit {
            Mock Get-BenchKitUninstallEntry { [pscustomobject]@{ DisplayName = '3DMark'; InstallLocation = 'C:\x' } }
            (Test-BenchKitToolInstalled -Tool ([pscustomobject]@{ id = '3dmark'; source = 'detect'; detectName = '^3DMark' })).Installed | Should -BeTrue
            Mock Get-BenchKitUninstallEntry { }
            (Test-BenchKitToolInstalled -Tool ([pscustomobject]@{ id = '3dmark'; source = 'detect'; detectName = '^3DMark' })).Installed | Should -BeFalse
        }
    }
}

Describe 'Install-BenchKitTool' {
    BeforeEach {
        Mock Test-BenchKitToolInstalled -ModuleName BenchKit { [pscustomobject]@{ Installed = $false; Path = $null } }
        Mock Invoke-BenchKitWinget -ModuleName BenchKit { [pscustomobject]@{ ExitCode = 0; Output = '' } }
        Mock Install-BenchKitUrlTool -ModuleName BenchKit { 'C:\fake' }
        # CI runners are elevated; tests that care about elevation say so themselves.
        Mock Test-BenchKitAdmin -ModuleName BenchKit { $false }
    }

    It '-WhatIf changes nothing' {
        $r = Install-BenchKitTool -Recommended -WhatIf
        @($r | Where-Object Status -ne 'WhatIf').Count | Should -Be 0
        Should -Invoke Invoke-BenchKitWinget -ModuleName BenchKit -Times 0 -ParameterFilter { $ArgumentList[0] -eq 'install' }
        Should -Invoke Install-BenchKitUrlTool -ModuleName BenchKit -Times 0
    }

    It 'skips tools that are already installed' {
        Mock Test-BenchKitToolInstalled -ModuleName BenchKit { [pscustomobject]@{ Installed = $true; Path = $null } }
        (Install-BenchKitTool -Id occt, cinebench).Status | Should -Be @('Skipped', 'Skipped')
        Should -Invoke Invoke-BenchKitWinget -ModuleName BenchKit -Times 0 -ParameterFilter { $ArgumentList[0] -eq 'install' }
        Should -Invoke Install-BenchKitUrlTool -ModuleName BenchKit -Times 0
    }

    It 'installs a winget tool silently with agreements accepted' {
        (Install-BenchKitTool -Id lhm -Confirm:$false).Status | Should -Be 'Installed'
        Should -Invoke Invoke-BenchKitWinget -ModuleName BenchKit -Times 1 -ParameterFilter {
            $ArgumentList[0] -eq 'install' -and $ArgumentList -contains 'LibreHardwareMonitor.LibreHardwareMonitor' -and
            $ArgumentList -contains '--silent' -and $ArgumentList -contains '--accept-package-agreements' -and $ArgumentList -contains '--exact'
        }
    }

    It 'treats "already installed" winget codes as Skipped and other codes as Failed' {
        Mock Invoke-BenchKitWinget -ModuleName BenchKit { [pscustomobject]@{ ExitCode = -1978335135; Output = '' } }
        (Install-BenchKitTool -Id lhm -Confirm:$false).Status | Should -Be 'Skipped'
        Mock Invoke-BenchKitWinget -ModuleName BenchKit { [pscustomobject]@{ ExitCode = 1; Output = "line`nboom" } }
        $r = Install-BenchKitTool -Id lhm -Confirm:$false -WarningAction SilentlyContinue
        $r.Status | Should -Be 'Failed'
        $r.Message | Should -Match 'boom'
    }

    It 'installs in machine scope when elevated, so winget accepts portable packages' {
        # Real failure 2026-12-12: elevated 'winget install' of LHM (zip/portable) exited 0x8A15007D.
        Mock Test-BenchKitAdmin -ModuleName BenchKit { $true }
        (Install-BenchKitTool -Id lhm -Confirm:$false).Status | Should -Be 'Installed'
        Should -Invoke Invoke-BenchKitWinget -ModuleName BenchKit -Times 1 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'install' -and ($ArgumentList -join ' ') -match '--scope machine' }
        Mock Test-BenchKitAdmin -ModuleName BenchKit { $false }
        (Install-BenchKitTool -Id lhm -Confirm:$false).Status | Should -Be 'Installed'
        Should -Invoke Invoke-BenchKitWinget -ModuleName BenchKit -Times 1 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'install' -and $ArgumentList -notcontains '--scope' }
    }

    It 'falls back to the default scope when a package has no machine-scope installer' {
        Mock Test-BenchKitAdmin -ModuleName BenchKit { $true }
        Mock Invoke-BenchKitWinget -ModuleName BenchKit { if ($ArgumentList -contains '--scope') { [pscustomobject]@{ ExitCode = -1978335216; Output = '' } } else { [pscustomobject]@{ ExitCode = 0; Output = '' } } }
        (Install-BenchKitTool -Id lhm -Confirm:$false).Status | Should -Be 'Installed'
        Should -Invoke Invoke-BenchKitWinget -ModuleName BenchKit -Times 2 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'install' }
    }

    It 'explains the elevation errors instead of printing a bare code' {
        Mock Invoke-BenchKitWinget -ModuleName BenchKit { [pscustomobject]@{ ExitCode = -1978335107; Output = '' } }
        $r = Install-BenchKitTool -Id lhm -Confirm:$false -WarningAction SilentlyContinue
        $r.Status | Should -Be 'Failed'
        $r.Message | Should -Match 'non-admin'
        Mock Invoke-BenchKitWinget -ModuleName BenchKit { [pscustomobject]@{ ExitCode = -1978335146; Output = '' } }
        (Install-BenchKitTool -Id lhm -Confirm:$false -WarningAction SilentlyContinue).Message | Should -Match 'non-admin'
    }

    It 'never installs a detect-only tool' {
        (Install-BenchKitTool -Id 3dmark -Confirm:$false).Status | Should -Be 'NotInstallable'
        Should -Invoke Invoke-BenchKitWinget -ModuleName BenchKit -Times 0 -ParameterFilter { $ArgumentList[0] -eq 'install' }
    }

    It 'accepts tools from the pipeline' {
        $r = Get-BenchKitTool -Id ycruncher -NoStatus | Install-BenchKitTool -Confirm:$false
        $r.Status | Should -Be 'Installed'
        Should -Invoke Install-BenchKitUrlTool -ModuleName BenchKit -Times 1
    }
}

Describe 'Url download' {
    BeforeAll {
        $payload = Join-Path $TestDrive 'payload'
        New-Item -ItemType Directory -Path (Join-Path $payload 'inner') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $payload 'inner/tool.exe') -Value 'x'
        $zip = Join-Path $TestDrive 'fake.zip'
        Compress-Archive -Path (Join-Path $payload '*') -DestinationPath $zip
        $hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
        Mock Invoke-WebRequest -ModuleName BenchKit { Copy-Item -LiteralPath (Join-Path (Get-PSDrive TestDrive).Root 'fake.zip') -Destination $OutFile }
    }

    It 'extracts to tools/<id> when the SHA256 matches' {
        $tool = [pscustomobject]@{ id = 'dl'; name = 'DL'; url = 'https://example.invalid/x.zip'; sha256 = $hash; archive = 'zip'; exe = 'tool.exe'; sizeMB = 1 }
        $dest = InModuleScope BenchKit -Parameters @{ T = $tool } { param($T) Install-BenchKitUrlTool -Tool $T }
        Join-Path $dest 'inner/tool.exe' | Should -Exist
        "$dest.partial" | Should -Not -Exist
    }

    It 'refuses a download whose SHA256 does not match' {
        $tool = [pscustomobject]@{ id = 'bad'; name = 'Bad'; url = 'https://example.invalid/x.zip'; sha256 = ('0' * 64); archive = 'zip'; exe = 'tool.exe'; sizeMB = 1 }
        { InModuleScope BenchKit -Parameters @{ T = $tool } { param($T) Install-BenchKitUrlTool -Tool $T } } | Should -Throw '*SHA256 mismatch*'
        Join-Path $TestDrive 'root/tools/bad' | Should -Not -Exist
    }
}
