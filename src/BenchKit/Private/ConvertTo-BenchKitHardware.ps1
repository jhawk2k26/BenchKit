function ConvertTo-BenchKitHardware {
    <#
    .SYNOPSIS
    Turns raw CIM data plus the CPU set layout into the BenchKit hardware object.
    Pure function so it can be tested with fake inputs. No serials, names or IDs.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [object]$Cpu,

        [object[]]$Gpu = @(),

        [int[]]$ChassisType = @(),

        [int]$BatteryCount = 0,

        [object]$Layout
    )

    $cpuName = ([string]$Cpu.Name -replace '\s+', ' ').Trim()
    $vendor = switch ([string]$Cpu.Manufacturer) {
        'GenuineIntel' { 'Intel' }
        'AuthenticAMD' { 'AMD' }
        default { [string]$Cpu.Manufacturer }
    }
    $cores = if ($Layout) { [int]$Layout.PhysicalCores } else { [int]$Cpu.NumberOfCores }
    $threads = if ($Layout) { [int]$Layout.LogicalProcessors } else { [int]$Cpu.NumberOfLogicalProcessors }

    # Dual-CCD X3D: two L3 domains, or more than 8 cores if the layout is unknown.
    $x3d = 'none'
    if ($vendor -eq 'AMD' -and $cpuName -match 'X3D') {
        $dual = if ($Layout -and $Layout.CacheDomains -gt 0) { $Layout.CacheDomains -gt 1 } else { $cores -gt 8 }
        $x3d = if ($dual) { 'dual' } else { 'single' }
    }

    # SMBIOS chassis types: portable/laptop/notebook/handheld/sub-notebook/tablet/convertible/detachable.
    $laptopTypes = 8, 9, 10, 11, 12, 14, 18, 21, 30, 31, 32
    $desktopTypes = 3, 4, 5, 6, 7, 13, 15, 16, 24, 35, 36
    $formFactor = if (@($ChassisType | Where-Object { $laptopTypes -contains $_ }).Count) { 'laptop' }
    elseif (@($ChassisType | Where-Object { $desktopTypes -contains $_ }).Count) { 'desktop' }
    elseif ($BatteryCount -gt 0) { 'laptop' }
    else { 'desktop' }

    $gpus = @($Gpu | Where-Object { $_ } | ForEach-Object { ConvertTo-BenchKitGpu -VideoController $_ })
    $primary = @($gpus | Where-Object { $_.Vendor -in 'NVIDIA', 'AMD' }) + @($gpus | Where-Object { $_.Vendor -eq 'Intel' }) + $gpus |
        Select-Object -First 1

    [pscustomobject]@{
        CpuName       = $cpuName
        CpuVendor     = $vendor
        Cores         = $cores
        Threads       = $threads
        PCores        = if ($Layout) { [int]$Layout.PCores } else { $null }
        ECores        = if ($Layout) { [int]$Layout.ECores } else { $null }
        Hybrid        = if ($Layout) { [bool]$Layout.Hybrid } else { $null }
        CacheDomains  = if ($Layout) { [int]$Layout.CacheDomains } else { $null }
        X3D           = $x3d
        FormFactor    = $formFactor
        GpuName       = if ($primary) { $primary.Name } else { $null }
        GpuVendor     = if ($primary) { $primary.Vendor } else { $null }
        GpuGeneration = if ($primary) { $primary.Generation } else { $null }
        Gpus          = $gpus
    }
}

function ConvertTo-BenchKitGpu {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [object]$VideoController
    )

    $name = ([string]$VideoController.Name -replace '\s+', ' ').Trim()
    $pnp = [string]$VideoController.PNPDeviceID
    $vendor = if ($pnp -match 'VEN_10DE') { 'NVIDIA' }
    elseif ($pnp -match 'VEN_1002') { 'AMD' }
    elseif ($pnp -match 'VEN_8086') { 'Intel' }
    else { 'Other' }

    $generations = [ordered]@{
        'RTX 50\d{2}'                   = 'Blackwell'
        'RTX 40\d{2}'                   = 'Ada Lovelace'
        'RTX 30\d{2}'                   = 'Ampere'
        'RX 9\d{3}'                     = 'RDNA 4'
        'RX 7\d{3}'                     = 'RDNA 3'
        'RX 6\d{3}'                     = 'RDNA 2'
        'Arc\(TM\) B\d{3}|Arc B\d{3}'   = 'Battlemage'
        'Arc\(TM\) A\d{3}|Arc A\d{3}'   = 'Alchemist'
    }
    $generation = $null
    foreach ($pattern in $generations.Keys) {
        if ($name -match $pattern) { $generation = $generations[$pattern]; break }
    }

    [pscustomobject]@{ Name = $name; Vendor = $vendor; Generation = $generation }
}
