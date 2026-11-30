param([string]$InstallDirectory='')
$ErrorActionPreference = 'Stop'
if ($args.Count -ne 0) { Write-Output 'Usage: install.ps1 [-InstallDirectory <folder>]'; exit 2 }
try {
    Import-Module (Join-Path $PSScriptRoot 'src/Installation.psm1') -Force
    Install-AiSwitch -Source $PSScriptRoot -InstallDirectory $InstallDirectory
    exit 0
} catch {
    Write-Output ('Install refused/failed: '+(Get-AiInstallationError $_.Exception.Message))
    Write-Output 'Keep the source checkout. Rerun its install.ps1 to recover owned staging before retrying.'
    exit 1
}
