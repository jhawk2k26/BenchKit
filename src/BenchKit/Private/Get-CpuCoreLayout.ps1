function Get-CpuCoreLayout {
    <#
    .SYNOPSIS
    Reads the CPU set table (GetSystemCpuSetInformation) to count physical cores,
    efficiency classes (hybrid P/E) and last-level cache domains (CCDs on AMD).
    Returns $null if the API is unavailable.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    if (-not ('BenchKit.Native.CpuSet' -as [type])) {
        Add-Type -Namespace 'BenchKit.Native' -Name 'CpuSet' -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool GetSystemCpuSetInformation(System.IntPtr Information, uint BufferLength, out uint ReturnedLength, System.IntPtr Process, uint Flags);
'@
    }

    $length = [uint32]0
    [void][BenchKit.Native.CpuSet]::GetSystemCpuSetInformation([IntPtr]::Zero, 0, [ref]$length, [IntPtr]::Zero, 0)
    if ($length -eq 0) { return $null }

    $buffer = [Runtime.InteropServices.Marshal]::AllocHGlobal([int]$length)
    try {
        if (-not [BenchKit.Native.CpuSet]::GetSystemCpuSetInformation($buffer, $length, [ref]$length, [IntPtr]::Zero, 0)) {
            return $null
        }
        $bytes = New-Object -TypeName byte[] -ArgumentList $length
        [Runtime.InteropServices.Marshal]::Copy($buffer, $bytes, 0, [int]$length)
    }
    finally {
        [Runtime.InteropServices.Marshal]::FreeHGlobal($buffer)
    }

    ConvertFrom-CpuSetBuffer -Bytes $bytes
}

function ConvertFrom-CpuSetBuffer {
    <#
    .SYNOPSIS
    Parses a SYSTEM_CPU_SET_INFORMATION buffer. Offsets: Size 0, Type 4, Group 12,
    CoreIndex 15, LastLevelCacheIndex 16, EfficiencyClass 18.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [byte[]]$Bytes
    )

    $sets = New-Object -TypeName System.Collections.Generic.List[object]
    $offset = 0
    while ($offset + 19 -le $Bytes.Length) {
        $size = [BitConverter]::ToUInt32($Bytes, $offset)
        $type = [BitConverter]::ToUInt32($Bytes, $offset + 4)
        if ($type -eq 0) {
            $group = [BitConverter]::ToUInt16($Bytes, $offset + 12)
            $entry = [pscustomobject]@{
                Core       = "$group`:$($Bytes[$offset + 15])"
                Cache      = "$group`:$($Bytes[$offset + 16])"
                Efficiency = [int]$Bytes[$offset + 18]
            }
            $sets.Add($entry)
        }
        if ($size -eq 0) { break }
        $offset += $size
    }
    if ($sets.Count -eq 0) { return $null }

    $cores = @($sets | Group-Object -Property Core | ForEach-Object { $_.Group[0] })
    $topClass = ($cores | Measure-Object -Property Efficiency -Maximum).Maximum
    $classes = @($cores | Select-Object -ExpandProperty Efficiency -Unique)
    $pCores = @($cores | Where-Object { $_.Efficiency -eq $topClass }).Count

    [pscustomobject]@{
        LogicalProcessors = $sets.Count
        PhysicalCores     = $cores.Count
        PCores            = $pCores
        ECores            = $cores.Count - $pCores
        Hybrid            = ($classes.Count -gt 1)
        CacheDomains      = @($sets | Select-Object -ExpandProperty Cache -Unique).Count
    }
}
