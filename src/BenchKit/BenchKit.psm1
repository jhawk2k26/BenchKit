Set-StrictMode -Version Latest

# Dot-source private helpers first, then public functions.
foreach ($folder in @('Private', 'Public')) {
    $path = Join-Path -Path $PSScriptRoot -ChildPath $folder
    if (Test-Path -LiteralPath $path) {
        Get-ChildItem -LiteralPath $path -Filter '*.ps1' -File | ForEach-Object {
            . $_.FullName
        }
    }
}

# Exports are controlled by FunctionsToExport in BenchKit.psd1.
