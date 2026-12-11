function Install-BenchKitTool {
    <#
    .SYNOPSIS
    Installs tools from winget or the publisher's URL. Already installed tools are
    skipped; detect-only tools are never installed. Supports -WhatIf and -Confirm.

    .EXAMPLE
    Install-BenchKitTool -Recommended -WhatIf

    .EXAMPLE
    Install-BenchKitTool -Id cinebench, ycruncher

    .EXAMPLE
    Get-BenchKitTool | Where-Object Category -eq 'gpu' | Install-BenchKitTool
    #>
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Id')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Id', ValueFromPipelineByPropertyName)]
        [string[]]$Id,

        [Parameter(Mandatory, ParameterSetName = 'Recommended')]
        [switch]$Recommended,

        # Reinstall url tools and skip the installed check.
        [switch]$Force
    )

    begin { $ids = New-Object -TypeName System.Collections.Generic.List[string] }
    process { if ($Id) { $ids.AddRange([string[]]$Id) } }
    end {
        $tools = if ($Recommended) { Get-BenchKitTool -Recommended -NoStatus:$Force } else { Get-BenchKitTool -Id ($ids | Select-Object -Unique) -NoStatus:$Force }
        foreach ($tool in $tools) {
            $def = $tool.Definition
            $status = 'Skipped'
            $message = 'Already installed.'
            if ($def.source -eq 'detect') {
                $status = if ($tool.Installed) { 'Skipped' } else { 'NotInstallable' }
                $message = if ($tool.Installed) { 'Already installed.' } else { "Detect only. Install $($def.name) yourself from its publisher." }
            }
            elseif ($Force -or -not $tool.Installed) {
                $action = if ($def.source -eq 'winget') { "winget install $($def.wingetId)" } else { "Download $($def.url) (~$($def.sizeMB) MB)" }
                if ($PSCmdlet.ShouldProcess($def.name, $action)) {
                    try {
                        $result = if ($def.source -eq 'winget') { Install-BenchKitWingetTool -Tool $def } else { [pscustomobject]@{ Status = 'Installed'; Message = (Install-BenchKitUrlTool -Tool $def) } }
                        $status = $result.Status
                        $message = $result.Message
                    }
                    catch {
                        $status = 'Failed'
                        $message = $_.Exception.Message
                        Write-Warning "$($def.name): $message"
                    }
                }
                else {
                    $status = 'WhatIf'
                    $message = $action
                }
            }
            [pscustomobject]@{ Id = $def.id; Name = $def.name; Status = $status; Message = $message }
        }
    }
}

function Install-BenchKitWingetTool {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [object]$Tool
    )

    $r = Invoke-BenchKitWinget -ArgumentList @('install', '--id', $Tool.wingetId, '--exact', '--source', 'winget', '--silent',
        '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
    # Codes from microsoft/winget-cli doc/windows/package-manager/winget/returnCodes.md
    switch ($r.ExitCode) {
        0 { [pscustomobject]@{ Status = 'Installed'; Message = $Tool.wingetId } }
        -1978334967 { [pscustomobject]@{ Status = 'Installed'; Message = 'Restart Windows to finish installing.' } }
        { $_ -in -1978335189, -1978335135, -1978334963 } { [pscustomobject]@{ Status = 'Skipped'; Message = 'Already installed.' } }
        default { throw ('winget exited with 0x{0:X8}. {1}' -f $r.ExitCode, ($r.Output -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 1)) }
    }
}
