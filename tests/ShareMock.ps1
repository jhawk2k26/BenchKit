# A local stand-in for the Phase 7 submit endpoint, for tests and for trying Share by hand.
# Plain TCP on 127.0.0.1 (no HTTP.sys URL reservation, no admin). Answers each POST with
# the next status from -Status (the last one repeats) and appends what it got to -LogPath
# as one JSON line: method, path, contentType, userAgent, body.
#
#   . .\tests\ShareMock.ps1
#   $mock = Start-BenchKitShareMock -Status 201 -LogPath "$env:TEMP\benchkit-mock.jsonl"
#   $env:BENCHKIT_SHARE_URL = $mock.Url     # then share from this same PowerShell
#   Stop-BenchKitShareMock -Mock $mock

function Start-BenchKitShareMock {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [int[]]$Status = @(201),
        [Parameter(Mandatory)][string]$LogPath
    )

    if (-not $PSCmdlet.ShouldProcess('127.0.0.1', 'Start the share mock server')) { return }
    $listener = New-Object -TypeName Net.Sockets.TcpListener -ArgumentList ([Net.IPAddress]::Loopback), 0
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $ps = [powershell]::Create()
    [void]$ps.AddScript({
            param($Listener, [int[]]$Status, [string]$LogPath)
            $ascii = [Text.Encoding]::ASCII
            $n = 0
            while ($true) {
                try { $client = $Listener.AcceptTcpClient() } catch { break }
                try {
                    $stream = $client.GetStream()
                    $stream.ReadTimeout = 10000
                    $buf = New-Object -TypeName byte[] -ArgumentList 65536
                    $data = New-Object -TypeName System.Collections.Generic.List[byte]
                    $headerEnd = -1
                    $sentContinue = $false
                    $length = 0
                    while ($true) {
                        if ($headerEnd -lt 0) {
                            $text = $ascii.GetString($data.ToArray())
                            $headerEnd = $text.IndexOf("`r`n`r`n")
                            if ($headerEnd -ge 0) {
                                $head = $text.Substring(0, $headerEnd)
                                if ($head -match '(?im)^Content-Length:\s*(\d+)') { $length = [int]$Matches[1] }
                                if (-not $sentContinue -and $head -match '(?im)^Expect:\s*100-continue') {
                                    $c = $ascii.GetBytes("HTTP/1.1 100 Continue`r`n`r`n"); $stream.Write($c, 0, $c.Length); $sentContinue = $true
                                }
                            }
                        }
                        if ($headerEnd -ge 0 -and $data.Count -ge $headerEnd + 4 + $length) { break }
                        $read = $stream.Read($buf, 0, $buf.Length)
                        if ($read -le 0) { break }
                        for ($i = 0; $i -lt $read; $i++) { $data.Add($buf[$i]) }
                    }
                    $all = $data.ToArray()
                    $head = $ascii.GetString($all, 0, [math]::Max(0, $headerEnd))
                    $body = [Text.Encoding]::UTF8.GetString($all, $headerEnd + 4, [math]::Min($length, $all.Length - $headerEnd - 4))
                    $first = ($head -split "`r`n")[0] -split ' '
                    $get = { param($name) if ($head -match "(?im)^${name}:\s*(.*)$") { $Matches[1].Trim() } else { '' } }
                    $line = [pscustomobject]@{ method = $first[0]; path = $first[1]; contentType = (& $get 'Content-Type'); userAgent = (& $get 'User-Agent'); body = $body } | ConvertTo-Json -Compress
                    [IO.File]::AppendAllText($LogPath, $line + "`n")
                    $code = $Status[[math]::Min($n, $Status.Count - 1)]
                    $n++
                    $reply = if ($code -lt 300) { '{"status":"pending"}' } elseif ($code -eq 409) { '{"status":"duplicate"}' } else { '{"error":"mock says ' + $code + '"}' }
                    $out = $ascii.GetBytes("HTTP/1.1 $code Mock`r`nContent-Type: application/json`r`nContent-Length: $($reply.Length)`r`nConnection: close`r`n`r`n$reply")
                    $stream.Write($out, 0, $out.Length)
                    $stream.Flush()
                }
                catch { [IO.File]::AppendAllText($LogPath, (@{ error = $_.Exception.Message } | ConvertTo-Json -Compress) + "`n") }
                finally { $client.Close() }
            }
        }).AddArgument($listener).AddArgument($Status).AddArgument($LogPath)
    $handle = $ps.BeginInvoke()
    [pscustomobject]@{ Url = "http://127.0.0.1:$port/v1/results"; Port = $port; Listener = $listener; PowerShell = $ps; Handle = $handle; LogPath = $LogPath }
}

function Stop-BenchKitShareMock {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][object]$Mock)

    if (-not $PSCmdlet.ShouldProcess("127.0.0.1:$($Mock.Port)", 'Stop the share mock server')) { return }
    $Mock.Listener.Stop()
    try { [void]$Mock.PowerShell.EndInvoke($Mock.Handle) } catch { Write-Verbose $_.Exception.Message }
    $Mock.PowerShell.Dispose()
}

function Get-BenchKitShareMockLog {
    [CmdletBinding()]
    [OutputType([object[]], [array])]
    param([Parameter(Mandatory)][object]$Mock)

    if (-not (Test-Path -LiteralPath $Mock.LogPath)) { return @() }
    @(Get-Content -LiteralPath $Mock.LogPath | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
}
