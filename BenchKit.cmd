@echo off
rem Opens BenchKit (or runs a command: BenchKit.cmd help) with the Windows PowerShell that ships with Windows.
rem -ExecutionPolicy Bypass applies to this one process only; it does not change your system setting.
rem PSModulePath is cleared for this process only: started from a PowerShell 7 prompt it would point
rem Windows PowerShell at PowerShell 7 modules it cannot load. Windows PowerShell rebuilds its default.
setlocal
set "PSModulePath="
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0BenchKit.ps1" %*
