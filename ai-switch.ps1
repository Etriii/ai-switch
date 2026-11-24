$ErrorActionPreference = 'Stop'
if ($args.Count -eq 1 -and $args[0] -eq '--version') { Write-Output 'ai-switch 0.1.0'; exit 0 }
if ($args.Count -eq 1 -and $args[0] -eq '--help') {
    Write-Output 'Usage: ai-switch [codex|claude] | --help | --version'
    Write-Output 'Protected account core only. Native switching is capability-blocked; picker is pending.'
    Write-Output 'Recovery API: Import-Module ./src/AiSwitch.psm1; Get-AiPendingRecovery -Provider codex'
    Write-Output 'Explicit recovery: Restore-AiPendingOperation -Provider codex -Confirm (requires a verified adapter).'
    exit 0
}
if ($args.Count -gt 1 -or ($args.Count -eq 1 -and $args[0] -notin @('codex','claude'))) {
    Write-Output 'Invalid arguments. Use ai-switch --help.'; exit 2
}
if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
    Write-Output 'Interactive input/output required. Use ai-switch --help.'; exit 2
}
Write-Output 'Native account operations are capability-blocked; picker is pending. Use --help.'
exit 3
