#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester block scoping')]
param()

BeforeDiscovery {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $profileFiles = Get-ChildItem -Path (Join-Path $repoRoot 'data/profiles') -Filter '*.json' |
        ForEach-Object { @{ Path = $_.FullName; Name = $_.Name } }

    # CPU name, vendor, cores, threads, L3 domains (0 = layout unknown), chassis, expected class.
    $cases = @(
        @{ Cpu = 'AMD Ryzen 9 9950X3D 16-Core Processor'; Vendor = 'AuthenticAMD'; Cores = 16; Cache = 2; Chassis = 3; Class = 'amd-zen5-x3d-dual' }
        @{ Cpu = 'AMD Ryzen 9 9900X3D 12-Core Processor'; Vendor = 'AuthenticAMD'; Cores = 12; Cache = 0; Chassis = 3; Class = 'amd-zen5-x3d-dual' }
        @{ Cpu = 'AMD Ryzen 9 9950X3D2 16-Core Processor'; Vendor = 'AuthenticAMD'; Cores = 16; Cache = 2; Chassis = 3; Class = 'amd-zen5-x3d-dual' }
        @{ Cpu = 'AMD Ryzen 7 9800X3D 8-Core Processor'; Vendor = 'AuthenticAMD'; Cores = 8; Cache = 1; Chassis = 3; Class = 'amd-zen5-x3d-single' }
        @{ Cpu = 'AMD Ryzen 7 9850X3D 8-Core Processor'; Vendor = 'AuthenticAMD'; Cores = 8; Cache = 0; Chassis = 3; Class = 'amd-zen5-x3d-single' }
        @{ Cpu = 'AMD Ryzen 9 9950X 16-Core Processor'; Vendor = 'AuthenticAMD'; Cores = 16; Cache = 2; Chassis = 3; Class = 'amd-zen5' }
        @{ Cpu = 'AMD Ryzen 5 9600 6-Core Processor'; Vendor = 'AuthenticAMD'; Cores = 6; Cache = 1; Chassis = 3; Class = 'amd-zen5' }
        @{ Cpu = 'AMD Ryzen 9 7950X3D 16-Core Processor'; Vendor = 'AuthenticAMD'; Cores = 16; Cache = 2; Chassis = 3; Class = 'amd-zen4-x3d-dual' }
        @{ Cpu = 'AMD Ryzen 7 7800X3D 8-Core Processor'; Vendor = 'AuthenticAMD'; Cores = 8; Cache = 1; Chassis = 3; Class = 'amd-zen4-x3d-single' }
        @{ Cpu = 'AMD Ryzen 5 7600 6-Core Processor'; Vendor = 'AuthenticAMD'; Cores = 6; Cache = 1; Chassis = 3; Class = 'amd-zen4' }
        @{ Cpu = 'AMD Ryzen 5 8600G w/ Radeon 760M Graphics'; Vendor = 'AuthenticAMD'; Cores = 6; Cache = 1; Chassis = 3; Class = 'amd-zen4' }
        @{ Cpu = 'Intel(R) Core(TM) Ultra 9 285K'; Vendor = 'GenuineIntel'; Cores = 24; Cache = 1; Chassis = 3; Class = 'intel-arrow-lake' }
        @{ Cpu = 'Intel(R) Core(TM) Ultra 7 270K Plus'; Vendor = 'GenuineIntel'; Cores = 24; Cache = 1; Chassis = 3; Class = 'intel-arrow-lake' }
        @{ Cpu = 'Intel(R) Core(TM) Ultra 5 250KF Plus'; Vendor = 'GenuineIntel'; Cores = 18; Cache = 1; Chassis = 3; Class = 'intel-arrow-lake' }
        @{ Cpu = '13th Gen Intel(R) Core(TM) i9-13900K'; Vendor = 'GenuineIntel'; Cores = 24; Cache = 1; Chassis = 3; Class = 'intel-raptor-lake' }
        @{ Cpu = '14th Gen Intel(R) Core(TM) i7-14700KF'; Vendor = 'GenuineIntel'; Cores = 20; Cache = 1; Chassis = 3; Class = 'intel-raptor-lake' }
        @{ Cpu = 'Intel(R) Core(TM) Ultra 9 285HX'; Vendor = 'GenuineIntel'; Cores = 24; Cache = 1; Chassis = 10; Class = 'laptop-generic' }
        @{ Cpu = 'AMD Ryzen 9 9955HX 16-Core Processor'; Vendor = 'AuthenticAMD'; Cores = 16; Cache = 2; Chassis = 10; Class = 'laptop-generic' }
        @{ Cpu = 'Intel(R) Core(TM) Ultra 7 255H'; Vendor = 'GenuineIntel'; Cores = 16; Cache = 1; Chassis = 35; Class = 'generic-safe' }
        @{ Cpu = 'Intel(R) Core(TM) i7-10700K CPU @ 3.80GHz'; Vendor = 'GenuineIntel'; Cores = 8; Cache = 1; Chassis = 3; Class = 'generic-safe' }
        @{ Cpu = 'AMD Ryzen 7 5800X3D 8-Core Processor'; Vendor = 'AuthenticAMD'; Cores = 8; Cache = 1; Chassis = 3; Class = 'generic-safe' }
    )
}

BeforeAll {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path $repoRoot 'src/BenchKit/BenchKit.psd1') -Force
}

AfterAll { Remove-Module BenchKit -ErrorAction SilentlyContinue }

Describe 'Class profiles' {
    It '<Name> has the required fields' -ForEach $profileFiles {
        $p = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
        foreach ($field in 'schemaVersion', 'id', 'name', 'priority', 'match', 'tweaks', 'toolDefaults', 'recipeOverrides', 'notes', 'scoreBand') {
            $p.PSObject.Properties.Name | Should -Contain $field
        }
        $p.id | Should -Be ([IO.Path]::GetFileNameWithoutExtension($Path))
        $p.scoreBand | Should -BeNullOrEmpty -Because 'score bands come from shared data, never guessed'
        if ($p.match.cpuName) { { [regex]::new($p.match.cpuName) } | Should -Not -Throw }
        if ($p.match.x3d) { $p.match.x3d | Should -BeIn 'none', 'single', 'dual' }
    }

    It 'has unique ids and priorities, and generic-safe matches everything last' {
        $all = InModuleScope BenchKit { Get-BenchKitProfileData }
        @($all.id | Select-Object -Unique).Count | Should -Be @($all).Count
        @($all.priority | Select-Object -Unique).Count | Should -Be @($all).Count
        $last = @($all)[-1]
        $last.id | Should -Be 'generic-safe'
        @($last.match.PSObject.Properties | Where-Object { $null -ne $_.Value }).Count | Should -Be 0
    }

    It 'dual-CCD X3D classes warn to keep Game Bar and Game Mode (rule 7)' {
        $dual = InModuleScope BenchKit { Get-BenchKitProfileData } | Where-Object { $_.match.x3d -eq 'dual' }
        @($dual).Count | Should -BeGreaterThan 0
        foreach ($p in $dual) { $p.notes | Should -Match 'Game Bar' }
    }
}

Describe 'Classification' {
    It '<Cpu> (chassis <Chassis>) is <Class>' -ForEach $cases {
        $cpu = [pscustomobject]@{ Name = $Cpu; Manufacturer = $Vendor; NumberOfCores = $Cores; NumberOfLogicalProcessors = $Cores * 2 }
        $layout = if ($Cache -gt 0) {
            [pscustomobject]@{ LogicalProcessors = $Cores * 2; PhysicalCores = $Cores; PCores = $Cores; ECores = 0; Hybrid = $false; CacheDomains = $Cache }
        }
        $hw = InModuleScope BenchKit -Parameters @{ C = $cpu; L = $layout; T = $Chassis } {
            param($C, $L, $T)
            ConvertTo-BenchKitHardware -Cpu $C -ChassisType $T -Layout $L
        }
        (Get-BenchKitClass -Hardware $hw).Id | Should -Be $Class
    }
}

Describe 'Hardware conversion' {
    It 'parses a CPU set buffer into P/E cores and cache domains' {
        $layout = InModuleScope BenchKit {
            # 2 P-cores x 2 threads (class 1) + 2 E-cores (class 0), one L3.
            $rows = @(@(0, 1), @(0, 1), @(1, 1), @(1, 1), @(2, 0), @(3, 0))
            $bytes = New-Object byte[] (32 * $rows.Count)
            for ($i = 0; $i -lt $rows.Count; $i++) {
                $o = 32 * $i
                [BitConverter]::GetBytes([uint32]32).CopyTo($bytes, $o)
                $bytes[$o + 15] = [byte]$rows[$i][0]
                $bytes[$o + 18] = [byte]$rows[$i][1]
            }
            ConvertFrom-CpuSetBuffer -Bytes $bytes
        }
        $layout.LogicalProcessors | Should -Be 6
        $layout.PhysicalCores | Should -Be 4
        $layout.PCores | Should -Be 2
        $layout.ECores | Should -Be 2
        $layout.Hybrid | Should -BeTrue
        $layout.CacheDomains | Should -Be 1
    }

    It 'prefers the discrete GPU and names its generation' {
        $hw = InModuleScope BenchKit {
            $cpu = [pscustomobject]@{ Name = 'x'; Manufacturer = 'GenuineIntel'; NumberOfCores = 8; NumberOfLogicalProcessors = 16 }
            $gpus = @(
                [pscustomobject]@{ Name = 'Intel(R) UHD Graphics 770'; PNPDeviceID = 'PCI\VEN_8086&DEV_4680' }
                [pscustomobject]@{ Name = 'AMD Radeon RX 9070 XT'; PNPDeviceID = 'PCI\VEN_1002&DEV_7550' }
            )
            ConvertTo-BenchKitHardware -Cpu $cpu -Gpu $gpus
        }
        $hw.GpuVendor | Should -Be 'AMD'
        $hw.GpuGeneration | Should -Be 'RDNA 4'
        @($hw.Gpus).Count | Should -Be 2
    }

    It 'treats an unknown chassis with a battery as a laptop' {
        $hw = InModuleScope BenchKit {
            $cpu = [pscustomobject]@{ Name = 'x'; Manufacturer = 'AuthenticAMD'; NumberOfCores = 8; NumberOfLogicalProcessors = 16 }
            ConvertTo-BenchKitHardware -Cpu $cpu -ChassisType 2 -BatteryCount 1
        }
        $hw.FormFactor | Should -Be 'laptop'
    }

    It 'carries no serials, hostname or user name' {
        $hw = InModuleScope BenchKit {
            $cpu = [pscustomobject]@{ Name = 'x'; Manufacturer = 'AuthenticAMD'; NumberOfCores = 8; NumberOfLogicalProcessors = 16; ProcessorId = 'SECRET' }
            ConvertTo-BenchKitHardware -Cpu $cpu
        }
        ($hw | ConvertTo-Json -Depth 5) | Should -Not -Match 'SECRET|Serial|ProcessorId'
    }
}

Describe 'Live detection' -Skip:(-not ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop')) {
    It 'detects this machine and resolves a class' {
        $class = Get-BenchKitClass
        $class.Hardware.CpuName | Should -Not -BeNullOrEmpty
        $class.Hardware.Cores | Should -BeGreaterThan 0
        $class.Id | Should -Not -BeNullOrEmpty
    }
}
