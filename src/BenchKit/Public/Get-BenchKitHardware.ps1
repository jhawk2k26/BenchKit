function Get-BenchKitHardware {
    <#
    .SYNOPSIS
    Detects CPU, GPU and form factor. Holds no serial numbers, hostname or user data.

    .EXAMPLE
    Get-BenchKitHardware
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $cpu = @(Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop)[0]
    $gpu = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue)
    $chassis = @(Get-CimInstance -ClassName Win32_SystemEnclosure -ErrorAction SilentlyContinue |
            ForEach-Object { $_.ChassisTypes } | Where-Object { $null -ne $_ } | ForEach-Object { [int]$_ })
    $batteries = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue).Count

    $layout = $null
    try { $layout = Get-CpuCoreLayout }
    catch { Write-Verbose "CPU set layout unavailable: $($_.Exception.Message)" }

    ConvertTo-BenchKitHardware -Cpu $cpu -Gpu $gpu -ChassisType $chassis -BatteryCount $batteries -Layout $layout
}
