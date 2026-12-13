@{
    RootModule           = 'BenchKit.psm1'
    ModuleVersion        = '2.0.0'
    GUID                 = 'bc1478bd-bd56-48cf-815c-888cc7fe212c'
    Author               = 'JHawk2k26'
    CompanyName          = 'WebPCDesigns'
    Copyright            = 'Copyright (c) 2026 JHawk2k26, owner of WebPCDesigns'
    Description          = 'Windows benchmark and stress-test kit: install tools, run a validation recipe, log sensors, report pass/fail.'
    PowerShellVersion    = '5.1'
    CompatiblePSEditions = @('Desktop', 'Core')
    FunctionsToExport    = @('Get-BenchKitInfo', 'Get-BenchKitHardware', 'Get-BenchKitClass', 'Get-BenchKitTool', 'Install-BenchKitTool', 'Get-BenchKitTweak', 'Invoke-BenchKitTweak', 'Undo-BenchKitTweak', 'New-BenchKitRestorePoint', 'Get-BenchKitRecipe', 'Invoke-BenchKitRun', 'Get-BenchKitResult', 'Export-BenchKitReport', 'Set-BenchKitResultNote', 'Compare-BenchKitResult', 'Get-BenchKitBackgroundApp', 'Stop-BenchKitBackgroundApp', 'Start-BenchKitBackgroundApp', 'ConvertTo-BenchKitShare', 'Send-BenchKitResult', 'Send-BenchKitOutbox', 'Show-BenchKitGui')
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()
    PrivateData          = @{
        PSData = @{
            Prerelease = 'dev'
            Tags       = @('benchmark', 'stress-test', 'windows', 'hardware')
            LicenseUri = 'https://github.com/jhawk2k26/BenchKit/blob/main/LICENSE'
            ProjectUri = 'https://github.com/jhawk2k26/BenchKit'
        }
    }
}
