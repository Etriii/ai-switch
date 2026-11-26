$ErrorActionPreference = 'Stop'
if ($args.Count -ne 0) { Write-Output 'Usage: powershell.exe -NoProfile -ExecutionPolicy Bypass -File "install.ps1"'; exit 2 }
try {
    Import-Module (Join-Path $PSScriptRoot 'src/Installation.psm1') -Force
    Install-AiSwitch -Source $PSScriptRoot
    exit 0
} catch {
    Write-Output ('Install refused/failed: '+(Get-AiInstallationError $_.Exception.Message))
    Write-Output 'Keep the source checkout. Rerun its install.ps1 to recover owned staging before retrying.'
    exit 1
}
