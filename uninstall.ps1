$ErrorActionPreference = 'Stop'
if ($args.Count -ne 0) { Write-Output 'Usage: powershell.exe -NoProfile -ExecutionPolicy Bypass -File "uninstall.ps1"'; exit 2 }
try {
    Import-Module (Join-Path $PSScriptRoot 'src/Installation.psm1') -Force
    Uninstall-AiSwitch
    exit 0
} catch {
    Write-Output ('Uninstall refused/failed: '+(Get-AiInstallationError $_.Exception.Message))
    Write-Output 'Keep the source checkout and runtime. See README.md for collector and installation recovery.'
    exit 1
}
