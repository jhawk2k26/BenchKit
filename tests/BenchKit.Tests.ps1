#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Pester shares BeforeDiscovery/BeforeAll variables across blocks; the analyzer cannot see that.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester block scoping')]
param()

BeforeDiscovery {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $sourceFiles = Get-ChildItem -Path $repoRoot -Recurse -File -Include '*.ps1', '*.psm1', '*.psd1' |
        Where-Object { $_.FullName -notmatch '[\\/](\.git|node_modules|\.wrangler)[\\/]' } |
        ForEach-Object { @{ Path = $_.FullName; Name = $_.FullName.Substring($repoRoot.Length + 1) } }
    # package-lock.json has an empty "" key, which Windows PowerShell 5.1's ConvertFrom-Json refuses; npm owns that file.
    $jsonFiles = Get-ChildItem -Path $repoRoot -Recurse -File -Filter '*.json' |
        Where-Object { $_.FullName -notmatch '[\\/](\.git|node_modules|\.wrangler)[\\/]' -and $_.Name -ne 'package-lock.json' } |
        ForEach-Object { @{ Path = $_.FullName; Name = $_.FullName.Substring($repoRoot.Length + 1) } }
}

BeforeAll {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $manifestPath = Join-Path -Path $repoRoot -ChildPath 'src/BenchKit/BenchKit.psd1'
}

Describe 'BenchKit module' {
    It 'has a valid manifest' {
        { Test-ModuleManifest -Path $manifestPath -ErrorAction Stop } | Should -Not -Throw
    }

    It 'imports and exports Get-BenchKitInfo' {
        Import-Module $manifestPath -Force
        (Get-Command -Module BenchKit).Name | Should -Contain 'Get-BenchKitInfo'
    }

    It 'reports the repository root and manifest version' {
        Import-Module $manifestPath -Force
        $info = Get-BenchKitInfo
        $info.Version | Should -Be (Import-PowerShellDataFile -LiteralPath $manifestPath).ModuleVersion
        (Resolve-Path $info.Root).Path | Should -Be (Resolve-Path $repoRoot).Path
    }

    AfterAll { Remove-Module BenchKit -ErrorAction SilentlyContinue }
}

Describe 'Source rules' {
    It '<Name> is ASCII-only' -ForEach $sourceFiles {
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }

    It '<Name> never assigns $profile' -ForEach $sourceFiles {
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        $assigns = $ast.FindAll({
                param($n)
                $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                $n.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
                $n.Left.VariablePath.UserPath -eq 'profile'
            }, $true)
        @($assigns).Count | Should -Be 0
    }
}

Describe 'Data files' {
    It '<Name> is valid JSON' -ForEach $jsonFiles {
        { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -ErrorAction Stop } | Should -Not -Throw
    }
}
