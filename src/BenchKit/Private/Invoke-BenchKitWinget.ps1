function Invoke-BenchKitWinget {
    <#
    .SYNOPSIS
    Runs winget.exe with the given arguments and returns its exit code and output.
    Kept tiny so tests can mock it.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string[]]$ArgumentList
    )

    $winget = Get-Command -Name 'winget.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $winget) {
        throw 'winget was not found. Install or update "App Installer" from the Microsoft Store.'
    }
    $output = & $winget.Source @ArgumentList 2>&1 | Out-String
    [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
}
