function New-AiCodexProcess($C,[string]$Home,[string]$Arguments='app-server') {
    $info=New-Object Diagnostics.ProcessStartInfo
    $info.FileName=$C.Binary;$info.Arguments=$Arguments;$info.UseShellExecute=$false
    $info.WorkingDirectory=$C.WorkingDirectory
    $info.EnvironmentVariables['CODEX_HOME']=$Home
    return $info
}

function Read-AiCodexConfiguration($C) {
    $wire=$null
    try {
        $wire=[AiSwitch.Wire]::new((New-AiCodexProcess $C $C.Home),10000)
        $null=Invoke-AiRpc $wire 1 'initialize' @{clientInfo=@{name='ai-switch';version='0.1.0'};capabilities=@{experimentalApi=$true}}
        $wire.Send('{"method":"initialized"}')
        $config=Invoke-AiRpc $wire 2 'config/read' @{includeLayers=$true}
        $requirements=Invoke-AiRpc $wire 3 'configRequirements/read' @{}
        return @{Configuration=$config;Requirements=$requirements.requirements}
    } finally {if($null -ne $wire){$wire.Dispose()}}
}

function Assert-AiCodexConfiguration($Metadata) {
    if($Metadata -isnot [hashtable] -or $Metadata.Configuration -isnot [hashtable] -or
       -not $Metadata.Configuration.ContainsKey('layers') -or $null -ne $Metadata.Requirements){Stop-Ai 'UnsupportedBackend' 'ManagedConfiguration'}
    $layers=@($Metadata.Configuration.layers);$effective=@{}
    for($i=$layers.Count-1;$i -ge 0;$i--) {
        $layer=$layers[$i]
        if($layer -isnot [hashtable] -or $layer.config -isnot [hashtable]){Stop-Ai 'UnsupportedBackend' 'ConfigurationLayer'}
        if($layer.ContainsKey('disabledReason') -and $layer.disabledReason){continue}
        if($layer.name.type -notin @('user','system')){Stop-Ai 'UnsupportedBackend' 'ConfigurationLayer'}
        if($layer.name.ContainsKey('profile') -and $layer.name.profile){Stop-Ai 'UnsupportedBackend' 'AuthenticationOptions'}
        foreach($key in $layer.config.Keys){$effective[$key]=$layer.config[$key]}
    }
    # Managed/custom routes, credential helpers and profiles have different ownership.
    if($effective.ContainsKey('model_provider') -and $effective.model_provider -cne 'openai'){Stop-Ai 'UnsupportedBackend' 'CustomProvider'}
    if(-not $effective.ContainsKey('cli_auth_credentials_store') -or $effective.cli_auth_credentials_store -cne 'file'){Stop-Ai 'UnsupportedBackend' 'CredentialStore'}
    if($effective.ContainsKey('model_providers')){Stop-Ai 'UnsupportedBackend' 'CustomProvider'}
    foreach($key in @('chatgpt_base_url','forced_login_method','forced_chatgpt_workspace_id','auth','auth_routes','profile','profiles')) {
        if($effective.ContainsKey($key)){Stop-Ai 'UnsupportedBackend' 'AuthenticationOptions'}
    }
    if($effective.ContainsKey('features')) {
        foreach($key in $effective.features.Keys){if($key -match 'auth|secret|gateway|federat'){Stop-Ai 'UnsupportedBackend' 'AuthenticationOptions'}}
    }
}

function Assert-AiCodexCapability($C) {
    foreach($entry in [Environment]::GetEnvironmentVariables().GetEnumerator()) {
        if($entry.Key -match '^(OPENAI_|CODEX_(API|ACCESS|AUTH|PROFILE|CONFIG|MANAGED|TOKEN|REFRESH|REVOKE|LOGIN|GATEWAY)|AZURE_OPENAI_)' -and
           -not [string]::IsNullOrWhiteSpace([string]$entry.Value)){Stop-Ai 'UnsupportedBackend' 'AuthOverride'}
    }
    if((Get-AiHash ([IO.File]::ReadAllBytes($C.Binary))) -cne $C.BinaryHash){Stop-Ai 'NativeVersionUnsupported'}
    # Refuse current custom routing without spawning a process against that home.
    $configPath=Join-Path $C.Home 'config.toml'
    if([IO.File]::Exists($configPath)) {
        $text=[IO.File]::ReadAllText($configPath)
        if($text -match '(?m)^\s*model_provider\s*=\s*["''](?!openai["''])'){Stop-Ai 'UnsupportedBackend' 'CustomProvider'}
    }
    if(& $C.Processes){Stop-Ai 'ProviderBusy'}
    Assert-AiCodexConfiguration (& $C.ReadConfiguration $C)
}

function Get-AiCodexIdentity($States) {
    $state=$States.credential
    if(-not $state.Exists){return $null}
    $auth=ConvertFrom-AiJson ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($state.Data)))
    if($auth -isnot [hashtable] -or ($auth.ContainsKey('OPENAI_API_KEY') -and $null -ne $auth.OPENAI_API_KEY) -or
       ($auth.ContainsKey('auth_mode') -and $auth.auth_mode -cne 'chatgpt') -or -not $auth.ContainsKey('tokens') -or $auth.tokens -isnot [hashtable]){Stop-Ai 'IdentityUnverified'}
    foreach($key in @('agent_identity','personal_access_token','bedrock_api_key','bedrock_access_keys')) {
        if($auth.ContainsKey($key) -and $null -ne $auth[$key]){Stop-Ai 'UnsupportedBackend'}
    }
    $tokens=$auth.tokens
    foreach($field in @('access_token','refresh_token','id_token','account_id')) {
        if(-not $tokens.ContainsKey($field) -or $tokens[$field] -isnot [string] -or [string]::IsNullOrWhiteSpace($tokens[$field])){Stop-Ai 'IdentityUnverified'}
    }
    $parts=$tokens.id_token.Split('.')
    if($parts.Length -ne 3 -or -not $parts[0] -or -not $parts[2] -or $parts[1].Length -gt 65536){Stop-Ai 'IdentityUnverified'}
    try {
        $payload=$parts[1].Replace('-','+').Replace('_','/')
        $payload=$payload.PadRight($payload.Length+((4-$payload.Length%4)%4),'=')
        $claims=ConvertFrom-AiJson ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)))
        $identity=$claims['https://api.openai.com/auth']
        if($identity -isnot [hashtable]){Stop-Ai 'IdentityUnverified'}
        $user=$null
        if($identity.ContainsKey('chatgpt_user_id')){$user=$identity.chatgpt_user_id}
        if(-not $user -and $identity.ContainsKey('user_id')){$user=$identity.user_id}
        if($user -isnot [string] -or -not $user -or $identity.chatgpt_account_id -cne $tokens.account_id){Stop-Ai 'IdentityUnverified'}
        $display=$user;if($claims.ContainsKey('email') -and $claims.email -is [string]){$display=$claims.email}
        return @{User=$user;Account=$tokens.account_id;Workspace=$tokens.account_id;Display=$display}
    } catch {Stop-Ai 'IdentityUnverified'}
}

function Initialize-AiCodexContext($C,[string]$Binary) {
    # The installed schema and tagged source were inspected for this exact binary.
    $expected='3f42b12274b353ecb3ec555e6c8d0a43f6c6cb29c3a546179bc12dee4855deb6'
    if((Get-AiHash ([IO.File]::ReadAllBytes($Binary))) -cne $expected){return}
    $C.Binary=$Binary;$C.BinaryHash=$expected;$C.WorkingDirectory=(Get-Location).ProviderPath
    $C.Backend='codex-chatgpt-file-v1'
    $C.Resources=@(@{Id='credential';Kind='File';Path=(Join-Path $C.Home 'auth.json')})
    $C.ReadConfiguration={param($Context) Read-AiCodexConfiguration $Context}
    $C.ReadUsage={param($Info) Invoke-AiCodexRead $Info}
    $C.RunLogin={param($Info)
        $process=[Diagnostics.Process]::Start($Info)
        try {$process.WaitForExit();return $process.ExitCode} finally {$process.Dispose()}
    }
    $context=$C
    $check=${function:Assert-AiCodexCapability}
    $C.Capability={& $check $context}.GetNewClosure()
    $C.Observe={param($States) Get-AiCodexIdentity $States}
    $C.Login={param($Context,$Journal) Invoke-AiCodexLogin $Context $Journal}
}

function New-AiCodexLoginHome($C,$J) {
    $path=Join-Path ([IO.Path]::GetDirectoryName($C.Store)) ('.codex-login-'+$J.Id)
    $J.LoginHome=$path
    Write-AiProtected $C 'pending.journal' $J
    $local=@{Store=$path;Resources=@();PathBoundary=$C.PathBoundary}
    Initialize-AiStore $local
    [IO.File]::WriteAllText((Join-Path $path 'config.toml'),"cli_auth_credentials_store = `"file`"`n")
    return $path
}

function Remove-AiCodexLoginHome($C,$J) {
    if(-not $J.ContainsKey('LoginHome')){return}
    $expected=Join-Path ([IO.Path]::GetDirectoryName($C.Store)) ('.codex-login-'+$J.Id)
    if($J.LoginHome -cne $expected){Stop-Ai 'JournalBindingMismatch'}
    if([IO.Directory]::Exists($expected)) {
        $local=@{Store=$expected;Resources=@();PathBoundary=$C.PathBoundary}
        Assert-AiPrivateAcl $local $expected
        foreach($entry in (Get-ChildItem -LiteralPath $expected -Force -Recurse)) {
            Assert-AiPath $local $entry.FullName
        }
        Remove-Item -LiteralPath $expected -Recurse -Force
    }
}

function Invoke-AiCodexLogin($C,$J) {
    $home=New-AiCodexLoginHome $C $J
    # Official login revokes a previous login in its target home; this home starts empty.
    $info=New-AiCodexProcess $C $home 'login'
    $code=& $C.RunLogin $info
    if($code -ne 0){return $code}
    $probe=$C.Clone();$probe.Home=$home
    $probe.Resources=@(@{Id='credential';Kind='File';Path=(Join-Path $home 'auth.json')})
    $state=Get-AiNativeState $probe
    $identity=Get-AiCodexIdentity $state
    if($null -eq $identity){Stop-Ai 'IdentityUnverified'}
    Set-AiNativePlan $C $J (Get-AiDesiredState $C (Get-AiSnapshot $probe $state) $J.Before)
    return 0
}

function Get-AiCodexLoginOwner($State) {
    if(-not $State.credential.Exists){return $null}
    $auth=ConvertFrom-AiJson ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($State.credential.Data)))
    if($auth.tokens.ContainsKey('login_owner_id') -and $auth.tokens.login_owner_id -is [string] -and $auth.tokens.login_owner_id){return $auth.tokens.login_owner_id}
    Stop-Ai 'UsageIsolationUnverified'
}

function Complete-AiCodexUsage($C,$J) {
    $expectedHome=Join-Path ([IO.Path]::GetDirectoryName($C.Store)) ('.codex-login-'+$J.Id)
    if($J.LoginHome -cne $expectedHome){Stop-Ai 'JournalBindingMismatch'}
    Assert-AiNativeState $C $J.Before
    $record=Read-AiProtected $C ($J.QueryId+'.record')
    Assert-AiRecord $C $record $J.QueryId
    if($record.Revision -cne $J.QueryRevision){Stop-Ai 'RecordConflict'}
    $probe=$C.Clone();$probe.Home=$J.LoginHome
    $probe.Resources=@(@{Id='credential';Kind='File';Path=(Join-Path $J.LoginHome 'auth.json')})
    $after=Get-AiNativeState $probe
    if(-not $after.credential.Exists){Stop-Ai 'ProbeRecoveryRequired'}
    $identity=Get-AiCodexIdentity $after
    if(-not (Test-AiIdentity $identity $record.Identity) -or (Get-AiCodexLoginOwner $after) -cne $J.QueryOwner){Stop-Ai 'IdentityMismatch'}
    $promotion=New-AiPromotion $C $record $identity (Get-AiSnapshot $probe $after) $J.Id
    $windows=@();$errorCode='UsageQueryFailed'
    if($J.ContainsKey('QueryWindows')){$windows=$J.QueryWindows;$errorCode=$J.QueryError}
    Set-AiRecordQuota $C $promotion.Record $windows 'Codex app-server' $errorCode
    $J.Promotions=@($promotion);$J.Identity=$identity;$J.After=$J.Before;$J.Phase='NativeVerified'
    Write-AiProtected $C 'pending.journal' $J
    Complete-AiPromotions $C $J
}

function Invoke-AiCodexUsage($C,[string]$Id) {
    Assert-AiReady $C -Processes
    if($C.Backend -cne 'codex-chatgpt-file-v1'){Stop-Ai 'UsageIsolationUnverified'}
    $lock=Enter-AiLock $C
    try {
        if(Test-AiPending $C){Stop-Ai 'RecoveryRequired'}
        $record=Read-AiProtected $C ($Id+'.record');Assert-AiRecord $C $record $Id
        $before=Get-AiNativeState $C;$active=Get-AiIdentity $C $before
        if($null -ne $active -and $active.User -ceq $record.Identity.User){Stop-Ai 'UsageActiveAccount'}
        $saved=Get-AiDesiredState $C $record.Snapshot $before
        $owner=Get-AiCodexLoginOwner $saved
        $j=New-AiJournal $C 'Usage' $before
        $j.QueryId=$Id;$j.QueryRevision=$record.Revision;$j.QueryOwner=$owner;$j.QueryStarted=$false
        $home=New-AiCodexLoginHome $C $j
        $probe=$C.Clone();$probe.Home=$home
        $probe.Resources=@(@{Id='credential';Kind='File';Path=(Join-Path $home 'auth.json')})
        $errorCode='';$response=$null
        try {
            $probeBefore=Get-AiNativeState $probe
            $state=Get-AiDesiredState $probe $record.Snapshot $probeBefore
            Write-AiFile $probe $probe.Resources[0].Path $state.credential $probeBefore.credential -Protected
            $j.QueryStarted=$true;Write-AiProtected $C 'pending.journal' $j
            $response=& $C.ReadUsage (New-AiCodexProcess $C $home)
            if($response.Account.userId -cne $record.Identity.User -or
               $response.Limits.accountId -cne $record.Identity.Account){Stop-Ai 'IdentityMismatch'}
            $j.QueryWindows=ConvertTo-AiCodexWindows $response.Limits
        } catch {$errorCode=Get-AiSafeError $_.Exception.Message;$j.QueryWindows=@()}
        $j.QueryError=$errorCode
        Write-AiProtected $C 'pending.journal' $j
        try {Complete-AiCodexUsage $C $j} catch {Stop-Ai 'RecoveryRequired'}
        return @{Status='Refreshed';Error=$errorCode}
    } finally {Exit-AiLock $lock}
}
