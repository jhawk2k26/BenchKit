# "Your score vs typical": the public baselines.json (server/tools/build-baselines.mjs,
# published to GitHub Pages by .github/workflows/baselines.yml), downloaded with a plain
# GET and cached in <root>/state/baselines.json. Nothing is sent. Every failure falls back
# to the cache or to "no baseline data"; nothing here throws into a run or the window.

function Get-BenchKitBaselineConfig {
    # URL: BENCHKIT_BASELINES_URL (environment), then data/config.json share.baselinesUrl.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $share = $null
    try { $share = Get-BenchKitValue (Read-BenchKitData -RelativePath 'config.json') 'share' $null } catch { $share = $null }
    $url = if ($env:BENCHKIT_BASELINES_URL) { $env:BENCHKIT_BASELINES_URL } else { [string](Get-BenchKitValue $share 'baselinesUrl' '') }
    [pscustomobject]@{
        Url        = $url.Trim()
        MaxAgeHours = [double](Get-BenchKitValue $share 'baselinesMaxAgeHours' 24)
        TimeoutSec = [int](Get-BenchKitValue $share 'baselinesTimeoutSec' 10)
    }
}

function Get-BenchKitBaselineCachePath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    Join-Path -Path (Join-Path -Path (Get-BenchKitRoot) -ChildPath 'state') -ChildPath 'baselines.json'
}

function Test-BenchKitBaselineData {
    # True when the object looks like baselines.json schema 1.
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][object]$Data)

    if ($null -eq $Data -or $Data -is [string] -or $Data -is [array]) { return $false }
    if ([string](Get-BenchKitValue $Data 'schemaVersion' '') -ne '1') { return $false }
    $null -ne $Data.PSObject.Properties['baselines']
}

function Invoke-BenchKitBaselineDownload {
    <#
    .SYNOPSIS
    GETs the baselines text. https, http to this PC, or file: (tests, offline copies).
    Throws on any failure. Kept apart so tests can mock it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Uri, [int]$TimeoutSec = 10)

    $u = $null
    if (-not [Uri]::TryCreate($Uri, [UriKind]::Absolute, [ref]$u)) { throw "Not a valid baselines URL: $Uri" }
    if ($u.IsFile) { return [IO.File]::ReadAllText($u.LocalPath) }
    $local = $u.Host -in 'localhost', '127.0.0.1', '[::1]', '::1'
    if ($u.Scheme -ne 'https' -and -not ($u.Scheme -eq 'http' -and $local)) { throw "The baselines URL must use https: $Uri" }
    if ($PSVersionTable.PSEdition -eq 'Desktop') { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 }
    $r = Invoke-WebRequest -Uri $Uri -Method Get -UserAgent "BenchKit/$((Get-BenchKitInfo).Version)" -TimeoutSec $TimeoutSec -UseBasicParsing -ErrorAction Stop
    $content = $r.Content
    if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
    [string]$content
}

function Read-BenchKitBaselineCache {
    # The cached copy for this URL, or $null (none, damaged, or from another URL).
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyString()][string]$Url = '')

    $path = Get-BenchKitBaselineCachePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try {
        $c = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        $data = Get-BenchKitValue $c 'data' $null
        if (-not (Test-BenchKitBaselineData -Data $data)) { throw 'not baselines data' }
        if ($Url -and [string](Get-BenchKitValue $c 'url' '') -ne $Url) { return $null }
        $at = [datetime]::Parse([string]$c.fetchedAt, [cultureinfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal)
        [pscustomobject]@{ Data = $data; FetchedAt = $at }
    }
    catch {
        Write-Verbose "Ignoring a damaged baselines cache $path ($($_.Exception.Message))."
        $null
    }
}

function Write-BenchKitBaselineCache {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][object]$Data, [Parameter(Mandatory)][datetime]$FetchedAt)

    $path = Get-BenchKitBaselineCachePath
    if (-not $PSCmdlet.ShouldProcess($path, 'Cache the downloaded baselines')) { return }
    $dir = Split-Path -Path $path -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $json = [pscustomobject][ordered]@{ schemaVersion = 1; url = $Url; fetchedAt = $FetchedAt.ToUniversalTime().ToString('o'); data = $Data } | ConvertTo-Json -Depth 8
    [IO.File]::WriteAllText($path, $json, (New-Object -TypeName Text.UTF8Encoding -ArgumentList $false))
}

function Get-BenchKitBaseline {
    <#
    .SYNOPSIS
    The baselines to compare against. Uses the cache while it is younger than
    MaxAgeHours (24), else downloads (timeout 10 s). Never throws. Source is Cache,
    Download, StaleCache (download failed, older copy used) or None (Data is $null).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([switch]$Refresh, [switch]$Offline)

    $out = { param($data, $at, $source, $msg) [pscustomobject]@{ Data = $data; FetchedAt = $at; Source = $source; Url = $cfg.Url; Message = $msg } }
    $cfg = $null
    try {
        $cfg = Get-BenchKitBaselineConfig
        $cache = Read-BenchKitBaselineCache -Url $cfg.Url
        $now = (Get-Date).ToUniversalTime()
        if ($cache -and -not $Refresh -and ($now - $cache.FetchedAt).TotalHours -lt $cfg.MaxAgeHours) { return & $out $cache.Data $cache.FetchedAt 'Cache' '' }
        if ($Offline -or -not $cfg.Url) {
            $why = if ($cfg.Url) { 'offline' } else { 'no baselines URL is set (data/config.json share.baselinesUrl)' }
            if ($cache) { return & $out $cache.Data $cache.FetchedAt 'StaleCache' "Using the copy from $($cache.FetchedAt.ToString('yyyy-MM-dd HH:mm')) UTC ($why)." }
            return & $out $null $null 'None' "No baseline data: $why."
        }
        try {
            $data = (Invoke-BenchKitBaselineDownload -Uri $cfg.Url -TimeoutSec $cfg.TimeoutSec) | ConvertFrom-Json
            if (-not (Test-BenchKitBaselineData -Data $data)) { throw 'the file is not baselines.json schema 1' }
        }
        catch {
            $why = ($_.Exception.Message -replace '\s+', ' ').Trim()
            if ($cache) { return & $out $cache.Data $cache.FetchedAt 'StaleCache' "Could not refresh ($why). Using the copy from $($cache.FetchedAt.ToString('yyyy-MM-dd HH:mm')) UTC." }
            return & $out $null $null 'None' "No baseline data: could not download it ($why)."
        }
        try { Write-BenchKitBaselineCache -Url $cfg.Url -Data $data -FetchedAt $now -Confirm:$false -WhatIf:$false }
        catch { Write-Verbose "Baselines not cached: $($_.Exception.Message)" }
        & $out $data $now 'Download' ''
    }
    catch {
        [pscustomobject]@{ Data = $null; FetchedAt = $null; Source = 'None'; Url = $(if ($cfg) { $cfg.Url } else { '' }); Message = "No baseline data: $($_.Exception.Message)" }
    }
}

function Get-BenchKitReportBaseline {
    # The comparison rows for a report, or @() when there is nothing to show. Never throws.
    [CmdletBinding()]
    [OutputType([object[]], [array])]
    param([Parameter(Mandatory)][object]$Result, [switch]$Offline)

    try { @(Compare-BenchKitBaseline -Result $Result -Offline:$Offline -WarningAction SilentlyContinue) }
    catch { Write-Verbose "No vs-typical section: $($_.Exception.Message)"; @() }
}
