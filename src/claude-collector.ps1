# Private native callback, never emits metadata onto the status line.
$ErrorActionPreference='Stop'
try {
    Import-Module (Join-Path $PSScriptRoot 'AiSwitch.psm1') -Force
    $module=Get-Module AiSwitch
    & $module { $null=Invoke-AiClaudeCollector ([Console]::In) }
    exit 0
} catch {exit 0}
