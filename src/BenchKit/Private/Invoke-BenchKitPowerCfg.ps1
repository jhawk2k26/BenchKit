function Invoke-BenchKitPowerCfg {
    <#
    .SYNOPSIS
    Runs powercfg.exe and returns its output. Throws on a non-zero exit code.
    Kept tiny so tests can mock it. Callers parse GUIDs and 0x values only,
    never the localized labels.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string[]]$ArgumentList
    )

    $exe = Join-Path -Path $env:SystemRoot -ChildPath 'System32\powercfg.exe'
    $output = & $exe @ArgumentList 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) {
        throw "powercfg $($ArgumentList -join ' ') failed ($LASTEXITCODE): $($output.Trim())"
    }
    $output
}

function Test-BenchKitAdmin {
    <#
    .SYNOPSIS
    True when the current process is elevated.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $principal = New-Object -TypeName Security.Principal.WindowsPrincipal -ArgumentList ([Security.Principal.WindowsIdentity]::GetCurrent())
    $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-BenchKitActiveScheme {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $out = Invoke-BenchKitPowerCfg -ArgumentList @('/getactivescheme')
    $m = [regex]::Match($out, '[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}')
    if (-not $m.Success) { throw "Could not read the active power plan from powercfg: $($out.Trim())" }
    $m.Value.ToLowerInvariant()
}

function Get-BenchKitPowerValue {
    <#
    .SYNOPSIS
    Reads one power setting's AC and DC index from a scheme. The last two 0x values
    in `powercfg /query` output are the current AC and DC index in every locale.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Scheme,
        [Parameter(Mandatory)][string]$Subgroup,
        [Parameter(Mandatory)][string]$Setting
    )

    $out = Invoke-BenchKitPowerCfg -ArgumentList @('/query', $Scheme, $Subgroup, $Setting)
    $hex = @([regex]::Matches($out, '0x([0-9a-fA-F]{1,8})\b') | ForEach-Object { $_.Groups[1].Value })
    if ($hex.Count -lt 2) { throw "Could not read power setting $Setting from powercfg." }
    [pscustomobject]@{
        Ac = [Convert]::ToUInt32($hex[$hex.Count - 2], 16)
        Dc = [Convert]::ToUInt32($hex[$hex.Count - 1], 16)
    }
}
