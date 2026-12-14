<#
.SYNOPSIS
BenchKit launcher. No arguments opens the window; a command runs the same engine
from the console.

.DESCRIPTION
    .\BenchKit.ps1                          open the GUI
    .\BenchKit.ps1 help                     list the commands
    .\BenchKit.ps1 tools                    list tools and whether they are installed
    .\BenchKit.ps1 install -Recommended -WhatIf
    .\BenchKit.ps1 run -Recipe quick -OpenReport
    .\BenchKit.ps1 results -Last 5
    .\BenchKit.ps1 typical -Path .\results\<stamp>.json    your scores vs the public baselines
    .\BenchKit.ps1 apps                     list background apps and their load
    .\BenchKit.ps1 run -CloseBackground     close High/Medium impact apps, then run
    .\BenchKit.ps1 share-json -Path .\results\<stamp>.json   show the exact JSON Share sends
    .\BenchKit.ps1 share -Path .\results\<stamp>.json        share it (asks first)
    .\BenchKit.ps1 outbox -WhatIf          list results waiting to be sent

Everything after the command is passed to the module function unchanged, so every
parameter of the function works here (Get-Help <function> lists them). A full
function name such as Get-BenchKitTool is accepted as the command too.

.EXAMPLE
.\BenchKit.ps1 run -WhatIf
#>
param(
    [string]$Command = 'gui'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'src/BenchKit/BenchKit.psd1') -Force

$commands = [ordered]@{
    'gui'           = 'Show-BenchKitGui'
    'info'          = 'Get-BenchKitInfo'
    'hardware'      = 'Get-BenchKitHardware'
    'class'         = 'Get-BenchKitClass'
    'tools'         = 'Get-BenchKitTool'
    'install'       = 'Install-BenchKitTool'
    'tweaks'        = 'Get-BenchKitTweak'
    'apply'         = 'Invoke-BenchKitTweak'
    'undo'          = 'Undo-BenchKitTweak'
    'restore-point' = 'New-BenchKitRestorePoint'
    'recipes'       = 'Get-BenchKitRecipe'
    'run'           = 'Invoke-BenchKitRun'
    'results'       = 'Get-BenchKitResult'
    'report'        = 'Export-BenchKitReport'
    'note'          = 'Set-BenchKitResultNote'
    'compare'       = 'Compare-BenchKitResult'
    'typical'       = 'Compare-BenchKitBaseline'
    'apps'          = 'Get-BenchKitBackgroundApp'
    'close-apps'    = 'Stop-BenchKitBackgroundApp'
    'restore-apps'  = 'Start-BenchKitBackgroundApp'
    'share-json'    = 'ConvertTo-BenchKitShare'
    'share'         = 'Send-BenchKitResult'
    'outbox'        = 'Send-BenchKitOutbox'
}

if ($Command -in 'help', '-h', '--help', '/?') {
    $commands.GetEnumerator() | ForEach-Object {
        [pscustomobject]@{ Command = $_.Key; Function = $_.Value; Does = ((Get-Help -Name $_.Value).Synopsis -replace '\s+', ' ').Trim() }
    }
    return
}

$function = if ($commands.Contains($Command)) { $commands[$Command] } elseif ($commands.Values -contains $Command) { $Command } else { $null }
if (-not $function) { throw "Unknown command '$Command'. Run .\BenchKit.ps1 help for the list." }

# $args keeps parameter names, so "-Recipe quick -WhatIf" binds by name in the function.
& $function @args
