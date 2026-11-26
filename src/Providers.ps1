function Get-AiSafeError([string]$Code) {
    $known = @('UnsupportedBackend','UnsupportedProvider','NativeCodexUnverified','NativeClaudeUnverified',
        'ProviderBusy','ProviderLocked','RecoveryRequired','ExternalConflict','ProtectedReadFailed',
        'ProtectedWriteFailed','RecordMissing','RecordConflict','InvalidRecordId','ConfirmationRequired',
        'UnmanagedImportRequired','UnmanagedWarningRequired','IdentityUnverified','IdentityMismatch',
        'LoginCancelled','LoginFailed','ReauthenticationRequired','SignedOut','InvalidData','InvalidRecord','InvalidSnapshot',
        'InvalidJournal','JournalBindingMismatch','InvalidSchema','UnsafeAcl','ReparsePoint',
        'UnknownStoreEntry','DuplicateStoreIdentity','InvalidAction','PathBoundary','InvalidResource',
        'IncompleteBoundary','MissingResourceDirectory','UsageQueryFailed','UsageIsolationUnverified',
        'ProtocolTimeout','ProtocolClosed','ProtocolOversized','ProtocolInvalid','ClaudeProvenanceUnverified',
        'CollectorOversized','CollectorInvalid','CollectorSettingsInvalid','CollectorExistingCommand',
        'CollectorOwnershipConflict','CollectorNotOwned','NativeVersionUnsupported','UsageActiveAccount',
        'ProbeRecoveryRequired','LoginRecoveryRequired')
    if ($Code -in $known) { return $Code }
    return 'OperationFailed'
}

function Get-AiHome([string]$Provider) {
    $name = 'CODEX_HOME'; $leaf='.codex'
    if ($Provider -eq 'claude') { $name='CLAUDE_CONFIG_DIR'; $leaf='.claude' }
    $value = [Environment]::GetEnvironmentVariable($name)
    if ([string]::IsNullOrWhiteSpace($value)) { $value = Join-Path $env:USERPROFILE $leaf }
    if (-not [IO.Path]::IsPathRooted($value)) { Stop-Ai 'UnsupportedBackend' }
    return [IO.Path]::GetFullPath($value).TrimEnd('\')
}

function Test-AiProviderBusy([string]$Provider, [scriptblock]$ProcessReader, [scriptblock]$ServiceReader) {
    try {
        if ($null -eq $ProcessReader -or $null -eq $ServiceReader) { return $true }
        $pattern = 'codex|openai'; if ($Provider -eq 'claude') { $pattern='claude|anthropic' }
        # Unattributed JS hosts are conservative blockers. No same-name or own-PID exemptions.
        foreach ($p in (& $ProcessReader)) {
            if ($p.ProcessName -match $pattern -or $p.ProcessName -eq 'node') { return $true }
        }
        foreach ($s in (& $ServiceReader)) {
            if (($s.Name -match $pattern -or $s.DisplayName -match $pattern) -and $s.Status -ne 'Stopped') { return $true }
        }
        return $false
    } catch { return $true }
}

function New-AiNativeContext([string]$Provider) {
    if ($Provider -notin @('codex','claude')) { Stop-Ai 'UnsupportedProvider' }
    $homePath = Get-AiHome $Provider
    $refusal = 'NativeCodexUnverified'; if ($Provider -eq 'claude') { $refusal='NativeClaudeUnverified' }
    $processObserver = ${function:Test-AiProviderBusy}
    $context = @{
        Provider=$Provider;Backend='unverified';Home=$homePath;Deferred=($Provider -eq 'claude');
        Store=(Join-Path $env:LOCALAPPDATA ('AI Switch\' + $Provider));Resources=@();
        PathBoundary={param($Path)};
        Capability={ throw [InvalidOperationException]::new($refusal) }.GetNewClosure();
        Processes={ & $processObserver $Provider { Get-Process -ErrorAction Stop } { Get-Service -ErrorAction Stop } }.GetNewClosure();
        Observe={ Stop-Ai 'IdentityUnverified' };Login={ Stop-Ai 'UnsupportedBackend' };
        CollectionCapability={ Stop-Ai 'ClaudeProvenanceUnverified' };
        Clock={ [DateTime]::UtcNow };BeforeWrite={param($Path)};Checkpoint={param($Name)};
        Protect={param([byte[]]$Bytes) return ,([Security.Cryptography.ProtectedData]::Protect($Bytes,$null,[Security.Cryptography.DataProtectionScope]::CurrentUser))};
        Unprotect={param([byte[]]$Bytes) return ,([Security.Cryptography.ProtectedData]::Unprotect($Bytes,$null,[Security.Cryptography.DataProtectionScope]::CurrentUser))}
    }
    if($Provider -eq 'codex') {
        $command=Get-Command 'codex.exe' -CommandType Application -ErrorAction SilentlyContinue
        if($null -ne $command){Initialize-AiCodexContext $context $command.Source}
    }
    return $context
}

function Get-AiProviderCapability {
    param([ValidateSet('codex','claude')][string]$Provider)
    $c = New-AiNativeContext $Provider
    $reason='';$supported=$false
    try {& $c.Capability;$supported=$true} catch {$reason=Get-AiSafeError $_.Exception.Message}
    [pscustomobject]@{Provider=$Provider;Home=$c.Home;NativeSupported=$supported;Reason=$reason;
        Scope='Windows subscription file storage only; live account acceptance is separate.'}
}

function Invoke-AiOfficialLogin($C) {
    Assert-AiReady $C -Processes
    # Not connected until a native adapter can establish/journal every login-owned resource.
    $command = Get-Command ($C.Provider + '.exe') -CommandType Application -ErrorAction Stop
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName=$command.Source; $info.UseShellExecute=$false
    $info.Arguments='login'; if ($C.Provider -eq 'claude') { $info.Arguments='auth login' }
    $info.RedirectStandardInput=$false; $info.RedirectStandardOutput=$false; $info.RedirectStandardError=$false
    $process = [Diagnostics.Process]::Start($info)
    try { $process.WaitForExit(); return $process.ExitCode }
    finally { $process.Dispose() }
}
