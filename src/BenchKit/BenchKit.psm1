Set-StrictMode -Version Latest

# Dot-source private helpers first, then public functions.
foreach ($folder in @('Private', 'Public')) {
    $path = Join-Path -Path $PSScriptRoot -ChildPath $folder
    if (Test-Path -LiteralPath $path) {
        foreach ($file in Get-ChildItem -LiteralPath $path -Filter '*.ps1' -File) {
            try { . $file.FullName }
            catch { throw "BenchKit failed to load $($file.Name): $($_.Exception.Message)" }
        }
    }
}

# Exports are controlled by FunctionsToExport in BenchKit.psd1.
