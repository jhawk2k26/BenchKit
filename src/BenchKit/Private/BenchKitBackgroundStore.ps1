# The closed-app list, <root>/state/background.json (gitignored). Written before an app
# is closed, so a crash or a killed BenchKit still knows what to bring back. Tied to the
# Windows boot it was written in: after a reboot the list is dropped (apps that start
# with Windows are back by then, and nothing was disabled).

function Get-BenchKitBackgroundStorePath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    Join-Path -Path (Join-Path -Path (Get-BenchKitRoot) -ChildPath 'state') -ChildPath 'background.json'
}

function Read-BenchKitBackgroundStore {
    <#
    .SYNOPSIS
    The saved entries from this boot. Entries from an earlier boot are dropped with a
    warning and the file is cleared.
    #>
    [CmdletBinding()]
    [OutputType([object[]], [array])]
    param()

    $path = Get-BenchKitBackgroundStorePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return @() }
    $data = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    $entries = @($data.apps | Where-Object { $_ })
    # pwsh 7 reads the ISO string back as a DateTime; compare in one format.
    $saved = if ($data.bootTime) { (ConvertTo-BenchKitUtc -Value $data.bootTime).ToString('yyyy-MM-ddTHH:mm:ssZ') } else { '' }
    if ($entries -and $saved -ne (Get-BenchKitBootTime)) {
        Write-Warning ('Windows restarted since BenchKit closed {0}. Nothing was disabled, so apps that start with Windows are back; start any others yourself.' -f (($entries | ForEach-Object { $_.name }) -join ', '))
        Write-BenchKitBackgroundStore -Entries @()
        return @()
    }
    $entries
}

function Write-BenchKitBackgroundStore {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Entries)

    $path = Get-BenchKitBackgroundStorePath
    if (-not $PSCmdlet.ShouldProcess($path, 'Write the closed background app list')) { return }
    if (-not @($Entries).Count) {
        Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        return
    }
    $dir = Split-Path -Path $path -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    $json = [pscustomobject][ordered]@{ schemaVersion = 1; bootTime = (Get-BenchKitBootTime); apps = @($Entries) } | ConvertTo-Json -Depth 5
    $tmp = "$path.tmp"
    [IO.File]::WriteAllText($tmp, $json, (New-Object -TypeName Text.UTF8Encoding -ArgumentList $false))
    Move-Item -LiteralPath $tmp -Destination $path -Force
}

function Get-BenchKitLaunchArgument {
    <#
    .SYNOPSIS
    The arguments part of a saved command line: '"C:\x\App.exe" /background' -> '/background'.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$CommandLine, [Parameter(Mandatory)][string]$Path)

    $c = ([string]$CommandLine).Trim()
    if (-not $c) { return '' }
    if ($c.StartsWith('"')) {
        $end = $c.IndexOf('"', 1)
        if ($end -lt 0) { return '' }
        return $c.Substring($end + 1).Trim()
    }
    if ($c.StartsWith($Path, [StringComparison]::OrdinalIgnoreCase)) { return $c.Substring($Path.Length).Trim() }
    $space = $c.IndexOf(' ')
    if ($space -lt 0) { '' } else { $c.Substring($space + 1).Trim() }
}

function Start-BenchKitUserProcess {
    <#
    .SYNOPSIS
    Starts an app as the normal user. From an elevated BenchKit that takes a one-shot
    scheduled task at Limited run level (the app must not inherit admin rights); the
    task is deleted again right after it starts.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string]$Arguments = ''
    )

    if (-not $PSCmdlet.ShouldProcess($FilePath, 'Start as the normal user')) { return }
    $dir = [IO.Path]::GetDirectoryName($FilePath)
    if (-not (Test-BenchKitAdmin)) {
        $start = @{ FilePath = $FilePath; WorkingDirectory = $dir; ErrorAction = 'Stop' }
        if ($Arguments) { $start.ArgumentList = $Arguments }
        Start-Process @start
        return
    }
    $name = 'BenchKit restore {0}' -f [guid]::NewGuid().ToString('N').Substring(0, 8)
    # The task runs cmd's "start", which hands the app off and ends at once. So the task
    # instance is over before it is deleted, and deleting it cannot take the app down.
    $cmdArgs = '/d /c start "" "{0}" {1}' -f $FilePath, $Arguments
    $action = New-ScheduledTaskAction -Execute (Join-Path -Path $env:SystemRoot -ChildPath 'System32\cmd.exe') -Argument $cmdArgs.TrimEnd() -WorkingDirectory $dir
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    try {
        Register-ScheduledTask -TaskName $name -Action $action -Principal $principal -Settings $settings -ErrorAction Stop | Out-Null
        Start-ScheduledTask -TaskName $name -ErrorAction Stop
        $watch = [Diagnostics.Stopwatch]::StartNew()
        do { Start-Sleep -Milliseconds 300 } while (($watch.Elapsed.TotalSeconds -lt 1.5 -or (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue).State -eq 'Running') -and $watch.Elapsed.TotalSeconds -lt 15)
    }
    finally { Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue }
}

function Test-BenchKitAppRunning {
    # True when a process runs from that exact path.
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Path)

    [bool](@(Get-BenchKitProcessSnapshot).Processes | Where-Object { $_.Path -and $_.Path -eq $Path } | Select-Object -First 1)
}
