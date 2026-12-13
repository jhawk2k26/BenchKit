function Test-BenchKitToolInstalled {
    <#
    .SYNOPSIS
    Detects one tool from tools.json. Returns Installed ($true, $false or $null when
    detection itself failed) and Path when known.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [object]$Tool
    )

    $installed = $false
    $path = $null
    switch ($Tool.source) {
        'winget' {
            try {
                $r = Invoke-BenchKitWinget -ArgumentList @('list', '--id', $Tool.wingetId, '--exact', '--accept-source-agreements', '--disable-interactivity')
                # 0 = found; 0x8A150014 (-1978335212) = no packages found.
                if ($r.ExitCode -eq 0) { $installed = $true }
                elseif ($r.ExitCode -ne -1978335212) { $installed = $null }
            }
            catch {
                Write-Warning $_.Exception.Message
                $installed = $null
            }
        }
        'url' {
            $dir = Join-Path -Path (Get-BenchKitRoot) -ChildPath ('tools/' + $Tool.id)
            if (Test-Path -LiteralPath $dir -PathType Container) {
                $exe = Get-ChildItem -LiteralPath $dir -Filter $Tool.exe -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($exe) { $installed = $true; $path = $exe.FullName }
            }
        }
        'detect' {
            $entry = Get-BenchKitUninstallEntry | Where-Object { $_.DisplayName -match $Tool.detectName } | Select-Object -First 1
            if ($entry) { $installed = $true; $path = $entry.InstallLocation }
        }
        default { throw "Unknown tool source '$($Tool.source)' for '$($Tool.id)'." }
    }
    [pscustomobject]@{ Installed = $installed; Path = $path }
}

function Get-BenchKitUninstallEntry {
    <#
    .SYNOPSIS
    Lists DisplayName and InstallLocation from the machine and user uninstall keys.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $keys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($key in $keys) {
        Get-ItemProperty -Path $key -ErrorAction SilentlyContinue |
            Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName } |
            ForEach-Object {
                $location = if ($_.PSObject.Properties['InstallLocation']) { $_.InstallLocation } else { $null }
                [pscustomobject]@{ DisplayName = $_.DisplayName; InstallLocation = $location }
            }
    }
}
