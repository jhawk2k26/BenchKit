# The share client's engine: build the sanitized share JSON from a result, check it,
# POST it, and keep what could not be sent in <root>/outbox (gitignored).
# Nothing here sends anything by itself: Send-BenchKitResult and Send-BenchKitOutbox call it.
# The payload is built from a whitelist, never by deleting fields from the result.

function Get-BenchKitShareConfig {
    # data/config.json's share block, with the endpoint resolved: -Endpoint, then
    # BENCHKIT_SHARE_URL, then submitUrl. Endpoint is '' when none is set.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([string]$Endpoint)

    $share = Get-BenchKitValue (Read-BenchKitData -RelativePath 'config.json') 'share' $null
    $url = if ($Endpoint) { $Endpoint } elseif ($env:BENCHKIT_SHARE_URL) { $env:BENCHKIT_SHARE_URL } else { [string](Get-BenchKitValue $share 'submitUrl' '') }
    [pscustomobject]@{
        Endpoint         = $url.Trim()
        MaxBytes         = [int](Get-BenchKitValue $share 'maxBytes' 65536)
        TimeoutSec       = [int](Get-BenchKitValue $share 'timeoutSec' 20)
        OutboxMaxAgeDays = [int](Get-BenchKitValue $share 'outboxMaxAgeDays' 30)
    }
}

function Test-BenchKitShareEndpoint {
    # Throws unless the URL is https, or plain http to this PC (a local mock).
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Uri)

    if (-not $Uri) { throw 'Sharing is not live yet: no submit URL is set (data/config.json share.submitUrl; the server is Phase 7). Nothing was sent.' }
    $u = $null
    if (-not [Uri]::TryCreate($Uri, [UriKind]::Absolute, [ref]$u)) { throw "Not a valid submit URL: $Uri" }
    $local = $u.Host -in 'localhost', '127.0.0.1', '[::1]', '::1'
    if ($u.Scheme -ne 'https' -and -not ($u.Scheme -eq 'http' -and $local)) { throw "The submit URL must use https (plain http only to localhost): $Uri" }
    if ($u.UserInfo) { throw 'The submit URL must not carry a user name or password.' }
}

function ConvertTo-BenchKitShareText {
    # Printable ASCII only, single spaces, at most $Max characters. $null stays $null.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Value, [int]$Max = 64)

    if ($null -eq $Value) { return $null }
    $s = ([string]$Value -replace '[^\x20-\x7E]', ' ' -replace '\s+', ' ').Trim()
    if ($s.Length -gt $Max) { $s = $s.Substring(0, $Max) }
    $s
}

function ConvertTo-BenchKitShareNumber {
    # A finite number rounded to 3 places, or $null.
    [CmdletBinding()]
    param([AllowNull()][object]$Value)

    if ($null -eq $Value -or $Value -is [bool]) { return $null }
    $d = 0.0
    if (-not [double]::TryParse([string]$Value, [Globalization.NumberStyles]::Float, [cultureinfo]::InvariantCulture, [ref]$d)) { return $null }
    if ([double]::IsNaN($d) -or [double]::IsInfinity($d)) { return $null }
    [math]::Round($d, 3)
}

function ConvertTo-BenchKitShareSetting {
    # Step settings: only short scalar values and lists of short tokens.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowNull()][object]$Settings)

    $out = [ordered]@{}
    if ($null -eq $Settings) { return [pscustomobject]$out }
    $token = '^[A-Za-z0-9 ._:+-]{0,32}$'
    foreach ($p in $Settings.PSObject.Properties) {
        if ($p.Name -notmatch '^[A-Za-z][A-Za-z0-9]{0,31}$') { continue }
        $v = $p.Value
        if ($v -is [bool]) { $out[$p.Name] = $v }
        elseif ($null -ne (ConvertTo-BenchKitShareNumber $v) -and $v -isnot [string]) { $out[$p.Name] = ConvertTo-BenchKitShareNumber $v }
        elseif ($v -is [string] -and $v -match $token) { $out[$p.Name] = $v }
        elseif ($v -is [array] -and @($v).Count -le 16 -and -not @($v | Where-Object { $_ -isnot [string] -or $_ -notmatch $token })) { $out[$p.Name] = @($v) }
    }
    [pscustomobject]$out
}

function Get-BenchKitShareId {
    # Same result, same id, on any PowerShell: the server drops repeats by it. A hash, so
    # it carries nothing readable.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$Result)

    $hw = Get-BenchKitValue $Result 'hardware' $null
    $started = Get-BenchKitValue $Result 'startedAt' $null
    $started = if ($started) { (ConvertTo-BenchKitUtc -Value $started).ToString('o', [cultureinfo]::InvariantCulture) } else { '' }
    $key = 'benchkit-share-v1|{0}|{1}|{2}|{3}' -f $started, (Get-BenchKitValue (Get-BenchKitValue $Result 'recipe' $null) 'id' ''), (Get-BenchKitValue (Get-BenchKitValue $Result 'class' $null) 'id' ''), (Get-BenchKitValue $hw 'CpuName' '')
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($key)) } finally { $sha.Dispose() }
    (($bytes | ForEach-Object { $_.ToString('x2') }) -join '').Substring(0, 32)
}

function ConvertTo-BenchKitSharePayload {
    <#
    .SYNOPSIS
    The sanitized share object for a result: hardware model names, class, recipe, step
    scores and statuses, peak temperatures, WHEA count, applied run tweak ids and the
    number of closed background apps. No notes, messages, reasons, paths, WHEA event
    text, app names, times of day or anything machine-specific (schema/share.schema.json).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][object]$Result)

    $t = { param($v, $m) ConvertTo-BenchKitShareText -Value $v -Max $m }
    $n = { param($v) ConvertTo-BenchKitShareNumber -Value $v }
    $hw = Get-BenchKitValue $Result 'hardware' $null
    $gpus = @(Get-BenchKitValue $hw 'Gpus' @() | Where-Object { $_ } | Select-Object -First 4 | ForEach-Object {
            [pscustomobject][ordered]@{ name = (& $t (Get-BenchKitValue $_ 'Name' $null) 96); vendor = (& $t (Get-BenchKitValue $_ 'Vendor' $null) 32); generation = (& $t (Get-BenchKitValue $_ 'Generation' $null) 32) }
        })
    $hardware = [pscustomobject][ordered]@{
        cpuName    = & $t (Get-BenchKitValue $hw 'CpuName' $null) 96
        cpuVendor  = & $t (Get-BenchKitValue $hw 'CpuVendor' $null) 32
        cores      = & $n (Get-BenchKitValue $hw 'Cores' $null)
        threads    = & $n (Get-BenchKitValue $hw 'Threads' $null)
        pCores     = & $n (Get-BenchKitValue $hw 'PCores' $null)
        eCores     = & $n (Get-BenchKitValue $hw 'ECores' $null)
        hybrid     = [bool](Get-BenchKitValue $hw 'Hybrid' $false)
        x3d        = & $t (Get-BenchKitValue $hw 'X3D' $null) 16
        formFactor = & $t (Get-BenchKitValue $hw 'FormFactor' $null) 16
        gpus       = $gpus
    }
    $steps = @(Get-BenchKitValue $Result 'steps' @() | Where-Object { $_ } | ForEach-Object {
            $score = Get-BenchKitValue $_ 'score' $null
            [pscustomobject][ordered]@{
                id           = & $t $_.id 32
                kind         = & $t $_.kind 32
                tool         = & $t (Get-BenchKitValue $_ 'tool' $null) 32
                settings     = ConvertTo-BenchKitShareSetting -Settings (Get-BenchKitValue $_ 'settings' $null)
                status       = & $t $_.status 16
                score        = $(if ($score -and $null -ne (& $n $score.value)) { [pscustomobject][ordered]@{ value = (& $n $score.value); unit = (& $t $score.unit 16); higherIsBetter = [bool]$score.higherIsBetter } } else { $null })
                durationSec  = & $n (Get-BenchKitValue $_ 'durationSec' $null)
                peakCpuTempC = & $n (Get-BenchKitValue $_ 'peakCpuTempC' $null)
                peakGpuTempC = & $n (Get-BenchKitValue $_ 'peakGpuTempC' $null)
            }
        })
    $s = Get-BenchKitValue $Result 'sensors' $null
    $g = Get-BenchKitValue $s 'gpu' $null
    $gpuSensors = $null
    if ($g) {
        $gpuSensors = [ordered]@{}
        foreach ($k in 'peakCoreTempC', 'peakHotSpotC', 'peakMemoryTempC', 'peakPowerW', 'peakCoreClockMHz', 'peakLoadPct') { $gpuSensors[$k] = & $n (Get-BenchKitValue $g $k $null) }
        $gpuSensors = [pscustomobject]$gpuSensors
    }
    $whea = Get-BenchKitValue $Result 'whea' $null
    $bg = Get-BenchKitValue $Result 'background' $null
    $load = { param($l) if ($l) { [pscustomobject][ordered]@{ cpuPct = (& $n (Get-BenchKitValue $l 'cpuPct' $null)); ramMB = (& $n (Get-BenchKitValue $l 'ramMB' $null)) } } else { $null } }
    $started = Get-BenchKitValue $Result 'startedAt' $null
    $date = $null
    if ($started) { $date = (ConvertTo-BenchKitUtc -Value $started).ToString('yyyy-MM-dd') }

    [pscustomobject][ordered]@{
        shareSchemaVersion = 1
        submissionId       = Get-BenchKitShareId -Result $Result
        benchkitVersion    = & $t (Get-BenchKitValue $Result 'benchkitVersion' $null) 32
        runDate            = $date
        status             = & $t (Get-BenchKitValue $Result 'status' $null) 16
        recipe             = [pscustomobject][ordered]@{ id = (& $t (Get-BenchKitValue (Get-BenchKitValue $Result 'recipe' $null) 'id' $null) 32); overridden = [bool](Get-BenchKitValue (Get-BenchKitValue $Result 'recipe' $null) 'overridden' $false) }
        class              = [pscustomobject][ordered]@{ id = (& $t (Get-BenchKitValue (Get-BenchKitValue $Result 'class' $null) 'id' $null) 48) }
        hardware           = $hardware
        steps              = $steps
        sensors            = [pscustomobject][ordered]@{
            source = & $t (Get-BenchKitValue $s 'source' 'none') 32; peakCpuTempC = & $n (Get-BenchKitValue $s 'peakCpuTempC' $null)
            peakGpuTempC = & $n (Get-BenchKitValue $s 'peakGpuTempC' $null); minPerfLimitPct = & $n (Get-BenchKitValue $s 'minPerfLimitPct' $null); gpu = $gpuSensors
        }
        whea               = [pscustomobject][ordered]@{ readable = [bool](Get-BenchKitValue $whea 'readable' $false); count = [int](& $n (Get-BenchKitValue $whea 'count' 0)) }
        tweaks             = @(Get-BenchKitValue $Result 'tweaks' @() | Where-Object { $_ -and (Get-BenchKitValue $_ 'status' '') -eq 'Applied' } | ForEach-Object { & $t $_.id 48 } | Select-Object -Unique)
        background         = $(if ($bg) { [pscustomobject][ordered]@{ closedCount = @(Get-BenchKitValue $bg 'closed' @()).Count; loadBefore = (& $load (Get-BenchKitValue $bg 'loadBefore' $null)); loadAfter = (& $load (Get-BenchKitValue $bg 'loadAfter' $null)) } } else { $null })
    }
}

function Test-BenchKitShareClean {
    <#
    .SYNOPSIS
    Last check on the exact text to send. Throws when it looks like it holds a path,
    the user or PC name, an address, a MAC, an e-mail or a product key, is not ASCII,
    or is too big. The payload is whitelisted already; this catches a bug in that.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Json, [int]$MaxBytes = 65536)

    $found = New-Object -TypeName System.Collections.Generic.List[string]
    if ([Text.Encoding]::UTF8.GetByteCount($Json) -gt $MaxBytes) { $found.Add("it is over $MaxBytes bytes") }
    if ($Json -match '[^\x09\x0A\x0D\x20-\x7E]') { $found.Add('it has non-ASCII characters') }
    $patterns = [ordered]@{
        'a file path'           = '(?i)\b[a-z]:\\\\|\\\\\\\\[a-z0-9]|/(users|home)/'
        'an IP address'         = '\b(25[0-5]|2[0-4]\d|1?\d?\d)(\.(25[0-5]|2[0-4]\d|1?\d?\d)){3}\b|(?i)\b[0-9a-f]{1,4}(:[0-9a-f]{0,4}){4,7}\b'
        'a MAC address'         = '(?i)\b([0-9a-f]{2}[:-]){5}[0-9a-f]{2}\b'
        'an e-mail address'     = '(?i)[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}'
        'a product key'         = '(?i)\b([a-z0-9]{5}-){4}[a-z0-9]{5}\b'
    }
    foreach ($k in $patterns.Keys) { if ($Json -match $patterns[$k]) { $found.Add("it looks like it holds $k") } }
    foreach ($pair in @(@('your user name', $env:USERNAME), @('this PC''s name', $env:COMPUTERNAME))) {
        $v = [string]$pair[1]
        if ($v.Length -ge 4 -and $Json -match ('(?i)(?<![a-z0-9])' + [regex]::Escape($v) + '(?![a-z0-9])')) { $found.Add("it holds $($pair[0])") }
    }
    if ($found.Count) { throw ('Not shared: {0}. Nothing was sent. Please report this as a BenchKit bug.' -f ($found -join '; ')) }
}

function ConvertTo-BenchKitShareJson {
    # The exact text that is shown and sent, checked.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$Result, [int]$MaxBytes = 65536)

    $json = ConvertTo-BenchKitSharePayload -Result $Result | ConvertTo-Json -Depth 8
    Test-BenchKitShareClean -Json $json -MaxBytes $MaxBytes
    $json
}
