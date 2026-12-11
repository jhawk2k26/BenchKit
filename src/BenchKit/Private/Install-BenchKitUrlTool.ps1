function Install-BenchKitUrlTool {
    <#
    .SYNOPSIS
    Downloads a url-source tool from its publisher, checks SHA256 when tools.json
    pins one, and extracts it to <root>/tools/<id>. Throws on any failure.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [object]$Tool
    )

    if ($Tool.archive -ne 'zip') { throw "Unsupported archive type '$($Tool.archive)' for '$($Tool.id)'." }

    $toolsRoot = Join-Path -Path (Get-BenchKitRoot) -ChildPath 'tools'
    $dest = Join-Path -Path $toolsRoot -ChildPath $Tool.id
    $staging = $dest + '.partial'
    $zip = Join-Path -Path ([IO.Path]::GetTempPath()) -ChildPath ('benchkit-{0}-{1}.zip' -f $Tool.id, [guid]::NewGuid().ToString('N'))

    # Zip in temp plus extracted copy; ask for 2.5x the download size on the tools drive.
    $needMB = [int]([double]$Tool.sizeMB * 2.5)
    $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($toolsRoot))
    $freeMB = [int]($drive.AvailableFreeSpace / 1MB)
    if ($freeMB -lt $needMB) { throw "$($Tool.name) needs about $needMB MB free on $($drive.Name); $freeMB MB available." }

    $oldProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'  # Windows PowerShell 5.1 downloads are very slow with the progress bar.
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        Write-Verbose "Downloading $($Tool.url)"
        Invoke-WebRequest -Uri $Tool.url -OutFile $zip -UseBasicParsing -ErrorAction Stop

        if ($Tool.PSObject.Properties['sha256'] -and $Tool.sha256) {
            $hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
            if ($hash -ne $Tool.sha256) { throw "SHA256 mismatch for $($Tool.name): expected $($Tool.sha256), got $hash." }
        }

        foreach ($dir in $staging, $dest) {
            if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
        }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($zip, $staging)
        Rename-Item -LiteralPath $staging -NewName (Split-Path -Path $dest -Leaf)
        $dest
    }
    finally {
        $ProgressPreference = $oldProgress
        Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
