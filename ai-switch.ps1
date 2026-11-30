$ErrorActionPreference = 'Stop'
if ($args.Count -eq 1 -and $args[0] -eq '--version') {
    $runtime = Import-PowerShellDataFile (Join-Path $PSScriptRoot 'runtime.psd1')
    Write-Output ('ai-switch '+$runtime.Version); exit 0
}
if ($args.Count -eq 1 -and $args[0] -eq '--help') {
    Write-Output 'Usage: ai-switch [codex|claude] | update [--source <folder>] | --help | --version'
    Write-Output 'Update the installed copy from the latest stable GitHub release, or from a local source folder.'
    Write-Output 'Keyboard account picker: Up/Down, Enter, Esc, U cached usage, R usage refresh, Ctrl+C cancel.'
    Write-Output 'Codex requires the inspected CLI and explicit unmanaged subscription file storage. Claude support is deferred.'
    Write-Output 'Usage refresh targets inactive Codex users; active-user refresh refuses to protect native credentials.'
    Write-Output 'Recovery API: Import-Module ./src/AiSwitch.psm1; Get-AiPendingRecovery -Provider codex'
    Write-Output 'Explicit recovery: Restore-AiPendingOperation -Provider codex -Confirm (requires a verified adapter).'
    exit 0
}
if ($args.Count -ge 1 -and $args[0] -eq 'update') {
    if ($args.Count -ne 1 -and ($args.Count -ne 3 -or $args[1] -ne '--source' -or [string]::IsNullOrWhiteSpace($args[2]))) {
        Write-Output 'Usage: ai-switch update [--source <folder>]'; exit 2
    }
    try {
        Import-Module (Join-Path $PSScriptRoot 'src/Update.psm1') -Force
        $source='';if($args.Count -eq 3){$source=$args[2]}
        Update-AiSwitch -Source $source
        exit 0
    } catch {Write-Output ('Update failed: '+$_.Exception.Message);exit 1}
}
if ($args.Count -gt 1 -or ($args.Count -eq 1 -and $args[0] -notin @('codex','claude'))) {
    Write-Output 'Invalid arguments. Use ai-switch --help.'; exit 2
}
if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
    Write-Output 'Interactive input/output required. Use ai-switch --help.'; exit 2
}
try {
    Import-Module (Join-Path $PSScriptRoot 'src/AiSwitch.psm1') -Force
    $provider='';if($args.Count -eq 1){$provider=$args[0]}
    exit (Start-AiPicker -Provider $provider)
} catch {Write-Output 'Account picker unavailable (diagnostics redacted).';exit 1}
