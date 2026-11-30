param([string]$InstallDirectory='')
$ErrorActionPreference = 'Stop'
if ($args.Count -ne 0) { Write-Output 'Usage: uninstall.ps1 [-InstallDirectory <folder>]'; exit 2 }
try {
    Import-Module (Join-Path $PSScriptRoot 'src/Installation.psm1') -Force
    Uninstall-AiSwitch -InstallDirectory $InstallDirectory
    exit 0
} catch {
    Write-Output ('Uninstall refused/failed: '+(Get-AiInstallationError $_.Exception.Message))
    Write-Output 'Keep the source checkout and runtime. See README.md for collector and installation recovery.'
    exit 1
}
