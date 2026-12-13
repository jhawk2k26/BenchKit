# Raw inputs for the background-app scan, one small function each so tests can mock
# them: the process list, the tray list, startup entries, security software, owners
# and per-process GPU load. None of them changes anything.

function Get-BenchKitProcessSnapshot {
    <#
    .SYNOPSIS
    Every process with the fields the scan needs, CPU time in 100 ns units and I/O byte
    counters, plus the time it was taken.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $now = [DateTime]::UtcNow
    $list = @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop | ForEach-Object {
            [pscustomobject]@{
                ProcessId       = [int]$_.ProcessId
                ParentProcessId = [int]$_.ParentProcessId
                Name            = [string]$_.Name
                Path            = [string]$_.ExecutablePath
                CommandLine     = [string]$_.CommandLine
                SessionId       = [int]$_.SessionId
                CpuTime         = [double]$_.KernelModeTime + [double]$_.UserModeTime
                WorkingSet      = [double]$_.WorkingSetSize
                IoBytes         = [double]$_.ReadTransferCount + [double]$_.WriteTransferCount
            }
        })
    [pscustomobject]@{ Taken = $now; Processes = $list }
}

function Get-BenchKitTrayPath {
    <#
    .SYNOPSIS
    Executable paths from HKCU\Control Panel\NotifyIconSettings, the list the Windows 11
    tray settings page reads. Undocumented, and it keeps apps that once had an icon, so
    the scan only uses it to tag processes that are running.
    #>
    [CmdletBinding()]
    [OutputType([string[]], [object[]], [array])]
    param()

    $key = 'HKCU:\Control Panel\NotifyIconSettings'
    if (-not (Test-Path -LiteralPath $key)) { return @() }
    @(Get-ChildItem -LiteralPath $key -ErrorAction SilentlyContinue | ForEach-Object {
            $p = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue
            if ($p -and $p.PSObject.Properties['ExecutablePath']) { Resolve-BenchKitKnownFolderPath -Path ([string]$p.ExecutablePath) }
        } | Where-Object { $_ } | Select-Object -Unique)
}

function Get-BenchKitStartupCommand {
    <#
    .SYNOPSIS
    The command text of everything set to start at logon: Run keys, both Startup
    folders (shortcut targets) and scheduled tasks with a logon trigger.
    #>
    [CmdletBinding()]
    [OutputType([string[]], [object[]], [array])]
    param()

    $out = New-Object -TypeName System.Collections.Generic.List[string]
    $runKeys = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
    foreach ($k in $runKeys) {
        $item = Get-ItemProperty -LiteralPath $k -ErrorAction SilentlyContinue
        if (-not $item) { continue }
        foreach ($p in $item.PSObject.Properties) { if ($p.Name -notlike 'PS*' -and $p.Value) { $out.Add([Environment]::ExpandEnvironmentVariables([string]$p.Value)) } }
    }
    $shell = $null
    foreach ($folder in [Environment]::GetFolderPath('Startup'), [Environment]::GetFolderPath('CommonStartup')) {
        if (-not $folder -or -not (Test-Path -LiteralPath $folder)) { continue }
        foreach ($f in Get-ChildItem -LiteralPath $folder -File -ErrorAction SilentlyContinue) {
            if ($f.Extension -ne '.lnk') { $out.Add($f.FullName); continue }
            try {
                if (-not $shell) { $shell = New-Object -ComObject WScript.Shell }
                $out.Add(('{0} {1}' -f $shell.CreateShortcut($f.FullName).TargetPath, $f.BaseName))
            }
            catch { $out.Add($f.BaseName) }
        }
    }
    try {
        foreach ($t in @(Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.State -ne 'Disabled' -and @($_.Triggers | Where-Object { $_ -and $_.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger' }) })) {
            foreach ($a in @($t.Actions | Where-Object { $_ -and $_.PSObject.Properties['Execute'] -and $_.Execute })) {
                $out.Add([Environment]::ExpandEnvironmentVariables(('{0} {1}' -f $a.Execute, $a.Arguments)))
            }
        }
    }
    catch { Write-Verbose "Scheduled tasks not read: $($_.Exception.Message)" }
    @($out)
}

function Get-BenchKitSecurityPath {
    <#
    .SYNOPSIS
    Folders of the antivirus products Windows Security Center knows about. Never touched.
    #>
    [CmdletBinding()]
    [OutputType([string[]], [object[]], [array])]
    param()

    try {
        @(Get-CimInstance -Namespace 'root/SecurityCenter2' -ClassName AntiVirusProduct -ErrorAction Stop | ForEach-Object {
                foreach ($p in $_.pathToSignedProductExe, $_.pathToSignedReportingExe) {
                    $full = [Environment]::ExpandEnvironmentVariables([string]$p)
                    if ($full) { [IO.Path]::GetDirectoryName($full) }
                }
            } | Where-Object { $_ } | Select-Object -Unique)
    }
    catch { @() }
}

function Test-BenchKitProcessOwner {
    <#
    .SYNOPSIS
    True when the process belongs to the user running BenchKit. Services and SYSTEM
    processes that sit in the user's session fail this.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][int]$ProcessId)

    try {
        $p = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $ProcessId" -ErrorAction Stop
        if (-not $p) { return $false }
        # A read, so it must run under -WhatIf too.
        $o = Invoke-CimMethod -InputObject $p -MethodName GetOwner -ErrorAction Stop -WhatIf:$false -Confirm:$false
        $o.ReturnValue -eq 0 -and $o.User -eq $env:USERNAME
    }
    catch { $false }
}

function Get-BenchKitGpuLoad {
    <#
    .SYNOPSIS
    Waits about Seconds while reading per-process GPU use from the GPU Engine counter.
    Returns @{ Available; ByPid } where ByPid maps a process id to its busiest engine
    type's %. Missing or localized counters: Available is $false and it just waits.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([int]$Seconds = 5)

    $byPid = @{}
    try {
        # Get-Counter waits one interval before its first sample, so two samples of half
        # the time (plus counter set-up) take about Seconds in all; the last covers the second half.
        $sets = @(Get-Counter -Counter '\GPU Engine(*)\Utilization Percentage' -SampleInterval ([int][math]::Max(1, [math]::Floor($Seconds / 2))) -MaxSamples 2 -ErrorAction Stop)
        $perEngine = @{}
        foreach ($s in @($sets[-1].CounterSamples)) {
            $m = [regex]::Match([string]$s.InstanceName, '^pid_(\d+)_.*_engtype_(.+)$')
            if (-not $m.Success) { continue }
            $k = '{0}|{1}' -f $m.Groups[1].Value, $m.Groups[2].Value
            $perEngine[$k] = $(if ($perEngine.ContainsKey($k)) { $perEngine[$k] } else { 0.0 }) + [double]$s.CookedValue
        }
        foreach ($k in $perEngine.Keys) {
            $id = [int]($k -split '\|')[0]
            if (-not $byPid.ContainsKey($id) -or $byPid[$id] -lt $perEngine[$k]) { $byPid[$id] = $perEngine[$k] }
        }
        @{ Available = $true; ByPid = $byPid }
    }
    catch {
        Write-Verbose "GPU Engine counter not readable: $($_.Exception.Message)"
        Start-Sleep -Seconds $Seconds
        @{ Available = $false; ByPid = $byPid }
    }
}

function Get-BenchKitAppDescription {
    # The file description (OneDrive.exe -> "Microsoft OneDrive"), else the file name.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    $d = $null
    try { $d = [Diagnostics.FileVersionInfo]::GetVersionInfo($Path).FileDescription } catch { $d = $null }
    if ($d -and $d.Trim()) { $d.Trim() } else { [IO.Path]::GetFileNameWithoutExtension($Path) }
}
