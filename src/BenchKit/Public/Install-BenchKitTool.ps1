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

    $base = @('install', '--id', $Tool.wingetId, '--exact', '--source', 'winget', '--silent',
        '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
    # Elevated, winget refuses to install a portable package (LHM, OCCT, FurMark's zip) in the
    # default user scope: 0x8A15007D, from EnsureNotRunningWithNonDefaultFullToken in winget-cli
    # PortableFlow.cpp (seen for real on 2026-12-12). Machine scope is allowed, and every tool in
    # tools.json has a machine-scope or portable installer (checked against winget-pkgs 2026-12-12).
    $elevated = Test-BenchKitAdmin
    $r = if ($elevated) { Invoke-BenchKitWinget -ArgumentList ($base + @('--scope', 'machine')) } else { Invoke-BenchKitWinget -ArgumentList $base }
    # 0x8A150010 NO_APPLICABLE_INSTALLER: the package has no machine-scope installer; try winget's default.
    if ($elevated -and $r.ExitCode -eq -1978335216) { $r = Invoke-BenchKitWinget -ArgumentList $base }
    # Codes from microsoft/winget-cli doc/windows/package-manager/winget/returnCodes.md
    switch ($r.ExitCode) {
        0 { [pscustomobject]@{ Status = 'Installed'; Message = $Tool.wingetId } }
        -1978334967 { [pscustomobject]@{ Status = 'Installed'; Message = 'Restart Windows to finish installing.' } }
        { $_ -in -1978335189, -1978335135, -1978334963 } { [pscustomobject]@{ Status = 'Skipped'; Message = 'Already installed.' } }
        -1978335107 { throw "winget will not install or update this portable app for your user from an administrator window (0x8A15007D). Run 'winget install --id $($Tool.wingetId)' from a normal (non-admin) PowerShell." }
        -1978335146 { throw "This installer refuses to run as administrator (0x8A150056). Install it from a normal (non-admin) BenchKit window." }
        default { throw ('winget exited with 0x{0:X8}. {1}' -f $r.ExitCode, ($r.Output -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 1)) }
    }
}
