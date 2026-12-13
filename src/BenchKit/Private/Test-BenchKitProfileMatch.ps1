function Test-BenchKitProfileMatch {
    <#
    .SYNOPSIS
    True when every non-null field in the class profile's match block fits the hardware.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [object]$ClassProfile,

        [Parameter(Mandatory)]
        [object]$Hardware
    )

    $map = @{ cpuVendor = 'CpuVendor'; cpuName = 'CpuName'; x3d = 'X3D'; formFactor = 'FormFactor'; hybrid = 'Hybrid'; gpuVendor = 'GpuVendor' }
    foreach ($rule in $ClassProfile.match.PSObject.Properties) {
        if ($null -eq $rule.Value) { continue }
        if (-not $map.ContainsKey($rule.Name)) { throw "Unknown match field '$($rule.Name)' in profile '$($ClassProfile.id)'." }
        $actual = $Hardware.($map[$rule.Name])
        if ($null -eq $actual) { return $false }
        $ok = if ($rule.Name -eq 'cpuName') { [string]$actual -match $rule.Value } else { $actual -eq $rule.Value }
        if (-not $ok) { return $false }
    }
    $true
}
