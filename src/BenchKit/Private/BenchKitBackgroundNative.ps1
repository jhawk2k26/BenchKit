# The few Win32 calls the background-app code needs: known-folder paths (the tray list
# stores paths as {KNOWNFOLDERID}\rest) and a polite close (WM_CLOSE to an app's
# top-level windows, hidden tray windows included). Compiled on first use, Windows only.
# Everything else calls these through small functions that tests mock.

function Initialize-BenchKitNative {
    [CmdletBinding()]
    param()

    if ('BenchKitNative' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class BenchKitNative
{
    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lParam);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] private static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr w, IntPtr l);
    [DllImport("shell32.dll")] private static extern int SHGetKnownFolderPath([MarshalAs(UnmanagedType.LPStruct)] Guid id, uint flags, IntPtr token, out IntPtr path);

    public static int CloseWindows(int[] pids)
    {
        HashSet<uint> wanted = new HashSet<uint>();
        foreach (int p in pids) { wanted.Add((uint)p); }
        List<IntPtr> found = new List<IntPtr>();
        EnumWindows(delegate (IntPtr h, IntPtr l) {
            uint pid;
            GetWindowThreadProcessId(h, out pid);
            if (wanted.Contains(pid)) { found.Add(h); }
            return true;
        }, IntPtr.Zero);
        int sent = 0;
        foreach (IntPtr h in found) { if (PostMessage(h, 0x0010, IntPtr.Zero, IntPtr.Zero)) { sent++; } }
        return sent;
    }

    public static string KnownFolder(Guid id)
    {
        IntPtr p;
        if (SHGetKnownFolderPath(id, 0, IntPtr.Zero, out p) != 0) { return null; }
        try { return Marshal.PtrToStringUni(p); } finally { Marshal.FreeCoTaskMem(p); }
    }
}
'@
}

function Send-BenchKitCloseMessage {
    <#
    .SYNOPSIS
    Posts WM_CLOSE to every top-level window of the processes. Returns how many windows
    got it (0 means the app has no window to ask).
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)][int[]]$ProcessId)

    Initialize-BenchKitNative
    [BenchKitNative]::CloseWindows($ProcessId)
}

function Resolve-BenchKitKnownFolderPath {
    <#
    .SYNOPSIS
    Turns '{6D809377-...}\Vendor\App.exe' into a real path. Plain paths come back as they are,
    unknown folder ids as $null.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Path)

    if (-not $Path) { return $null }
    $m = [regex]::Match($Path, '^\{([0-9A-Fa-f-]{36})\}(.*)$')
    if (-not $m.Success) { return [Environment]::ExpandEnvironmentVariables($Path) }
    $base = $null
    try {
        Initialize-BenchKitNative
        $base = [BenchKitNative]::KnownFolder([guid]$m.Groups[1].Value)
    }
    catch { $base = $null }
    if (-not $base) { return $null }
    $base.TrimEnd('\') + $m.Groups[2].Value
}

function Wait-BenchKitProcessExit {
    <#
    .SYNOPSIS
    Waits up to TimeoutSec for the processes to exit. Returns the ids still running.
    #>
    [CmdletBinding()]
    [OutputType([int[]], [object[]], [array])]
    param(
        [Parameter(Mandatory)][int[]]$ProcessId,
        [int]$TimeoutSec = 10
    )

    $watch = [Diagnostics.Stopwatch]::StartNew()
    do {
        $left = @($ProcessId | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
        if (-not $left) { return @() }
        Start-Sleep -Milliseconds 250
    } while ($watch.Elapsed.TotalSeconds -lt $TimeoutSec)
    $left
}

function Get-BenchKitBootTime {
    # When Windows last started, as an ISO string: a saved closed-app list is stale after a reboot.
    [CmdletBinding()]
    [OutputType([string])]
    param()

    try { (Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
    catch { '' }
}
