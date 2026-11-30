$module=Import-Module (Join-Path $PSScriptRoot '../src/AiSwitch.psm1') -Force -PassThru
$count=& $module {
    param($Root,$Tests)
    . (Join-Path $Tests 'Fixture.ps1')
    $script:Count=0
    function Check($Condition,[string]$Name){$script:Count++;if(-not $Condition){throw ('Assertion failed: '+$Name)}}
    function Fails([scriptblock]$Action,[string]$Code){$caught=$false;try{& $Action|Out-Null}catch{$caught=$_.Exception.Message -ceq $Code};Check $caught ('Expected refusal '+$Code)}
    function New-CodexSnapshot([string]$User,[string]$Owner,[string]$Refresh='synthetic-refresh') {
        $claims=@{'https://api.openai.com/auth'=@{chatgpt_user_id=$User;chatgpt_account_id=('workspace-'+$User)};email=($User+'@example.invalid')}
        $payload=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($claims|ConvertTo-Json -Depth 8 -Compress))).TrimEnd('=').Replace('+','-').Replace('/','_')
        $auth=@{OPENAI_API_KEY=$null;auth_mode='chatgpt';tokens=@{id_token=('header.'+$payload+'.signature');access_token='synthetic-access';refresh_token=$Refresh;account_id=('workspace-'+$User);login_owner_id=$Owner;future=@{keep=42}}}
        return @{credential=@{Exists=$true;Data=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($auth|ConvertTo-Json -Depth 10 -Compress)))}}
    }
    $metadata=@{Configuration=@{layers=@(@{name=@{type='user';profile=$null};config=@{cli_auth_credentials_store='file'}})};Requirements=$null}
    Assert-AiCodexConfiguration $metadata;Check $true 'native-resolved explicit file storage accepted'
    $metadata.Configuration.layers[0].config.model_provider='custom'
    try {Assert-AiCodexConfiguration $metadata;throw 'ExpectedRefusal'} catch {
        Check ($_.Exception.Message -ceq 'UnsupportedBackend' -and $_.Exception.Data['AiReason'] -ceq 'CustomProvider') 'custom route refusal carries safe actionable reason'
        Check ((Get-AiErrorMessage $_.Exception) -contains 'model_provider = "openai"') 'custom route guidance targets standard OpenAI'
    }
    $metadata.Configuration.layers[0].config.Remove('model_provider')
    foreach($bad in @('keyring','auto','ephemeral')) {
        $metadata.Configuration.layers[0].config.cli_auth_credentials_store=$bad
        Fails {Assert-AiCodexConfiguration $metadata} 'UnsupportedBackend'
    }
    try {Assert-AiCodexConfiguration $metadata;throw 'ExpectedRefusal'} catch {
        Check ($_.Exception.Message -ceq 'UnsupportedBackend' -and $_.Exception.Data['AiReason'] -ceq 'CredentialStore') 'credential store refusal carries distinct safe reason'
    }
    $metadata.Configuration.layers[0].config.cli_auth_credentials_store='file'
    $metadata.Requirements=@{cliAuthCredentialsStore='file'}
    Fails {Assert-AiCodexConfiguration $metadata} 'UnsupportedBackend'
    $metadata.Requirements=$null
    foreach($key in @('auth_routes','profiles','chatgpt_base_url','model_providers')) {
        $metadata.Configuration.layers[0].config[$key]=@{}
        Fails {Assert-AiCodexConfiguration $metadata} 'UnsupportedBackend'
        $metadata.Configuration.layers[0].config.Remove($key)
    }
    $metadata.Configuration.layers[0].name.type='project'
    Fails {Assert-AiCodexConfiguration $metadata} 'UnsupportedBackend'
    $metadata.Configuration.layers[0].name.type='user'
    $c=New-FixtureContext (Join-Path $Root 'codex-native') 'codex'
    $c.Backend='codex-chatgpt-file-v1';$c.Resources=@(@{Id='credential';Kind='File';Path=(Join-Path $c.Home 'auth.json')})
    $boundaryRoot=[IO.Path]::GetDirectoryName($c.Store)
    $c.PathBoundary={param($Path) if(-not $Path.StartsWith($boundaryRoot+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'FixtureEscape'}}.GetNewClosure()
    $c.Observe={param($States) Get-AiCodexIdentity $States}
    $c.Binary='synthetic-never-launched.exe';$c.WorkingDirectory=$c.Home
    $c.Available=$true
    $settings=Join-Path $c.Home 'config.toml';[IO.File]::WriteAllText($settings,'fixture-settings-sentinel')
    $hash=Get-AiHash ([IO.File]::ReadAllBytes($settings))
    Set-FixtureNative $c (New-CodexSnapshot 'one' 'login-one')
    $one=Invoke-AiOperation $c 'Save'
    $c.Login={param($Context,$Journal) Invoke-AiCodexLogin $Context $Journal}
    $c.RunLogin={param($Info)
        $home=$Info.EnvironmentVariables['CODEX_HOME']
        $snapshot=New-CodexSnapshot 'two' 'login-two'
        [IO.File]::WriteAllBytes((Join-Path $home 'auth.json'),[Convert]::FromBase64String($snapshot.credential.Data))
        return 0
    }
    $two=Invoke-AiOperation $c 'Add'
    Check ((Get-AiIdentity $c (Get-AiNativeState $c)).User -ceq 'two') 'native format login activates verified second identity'
    Check ((Get-AiRecords $c).Count -eq 2) 'both native format identities retained'
    $valid=Get-AiNativeState $c
    $invalid=New-CodexSnapshot 'two' 'login-two'
    $badAuth=ConvertFrom-AiJson ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($invalid.credential.Data)))
    $badAuth.OPENAI_API_KEY=''
    $invalid.credential.Data=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($badAuth|ConvertTo-Json -Depth 10 -Compress)))
    $badState=Get-AiDesiredState $c $invalid $valid
    Fails {Get-AiCodexIdentity $badState} 'IdentityUnverified'
    Check (@(Get-ChildItem -LiteralPath $boundaryRoot -Force -Directory -Filter '.codex-login-*').Count -eq 0) 'successful isolated login home cleaned'
    $c.RunLogin={param($Info) return 130}
    Fails {Invoke-AiOperation $c 'Add'} 'LoginCancelled'
    Check ((Get-AiIdentity $c (Get-AiNativeState $c)).User -ceq 'two') 'cancelled isolated login preserves active credentials'
    $c.RunLogin={param($Info)
        $snapshot=New-CodexSnapshot 'other' 'login-other'
        [IO.File]::WriteAllBytes((Join-Path $Info.EnvironmentVariables['CODEX_HOME'] 'auth.json'),[Convert]::FromBase64String($snapshot.credential.Data))
        return 0
    }
    Fails {Invoke-AiOperation $c 'Reauthenticate' $one.Id} 'IdentityMismatch'
    Check ((Get-AiIdentity $c (Get-AiNativeState $c)).User -ceq 'two' -and (Get-AiRecords $c).Count -eq 2) 'wrong-account isolated reauthentication restores original login'
    $c.ReadUsage={param($Info)
        $snapshot=New-CodexSnapshot 'one' 'login-one' 'synthetic-rotated'
        [IO.File]::WriteAllBytes((Join-Path $Info.EnvironmentVariables['CODEX_HOME'] 'auth.json'),[Convert]::FromBase64String($snapshot.credential.Data))
        return @{Account=@{userId='one'};Limits=@{accountId='workspace-one';rateLimits=@{primary=@{usedPercent=25;windowDurationMins=300;resetsAt=1795568400}}}}
    }
    $before=Get-AiNativeState $c
    $null=Invoke-AiCodexUsage $c $one.Id
    Check (Test-AiSameState $before.credential (Get-AiNativeState $c).credential) 'inactive usage preserves active credential bytes and ACL'
    $r=Read-AiProtected $c ($one.Id+'.record')
    Check ($r.Quota.Windows[0].Used -eq 25 -and $r.Quota.Success) 'account-verified native quota stored'
    $rotated=ConvertFrom-AiJson ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($r.Snapshot.credential.Data)))
    Check ($rotated.tokens.refresh_token -ceq 'synthetic-rotated' -and $rotated.tokens.future.keep -eq 42) 'rotation and unknown credential fields retained'
    Fails {Invoke-AiCodexUsage $c $two.Id} 'UsageActiveAccount'
    $success=$r.Quota.Success
    $c.ReadUsage={param($Info) throw [InvalidOperationException]::new('ProtocolTimeout')}
    $result=Invoke-AiCodexUsage $c $one.Id
    $r=Read-AiProtected $c ($one.Id+'.record')
    Check ($result.Error -ceq 'ProtocolTimeout' -and $r.Quota.Success -ceq $success -and $r.Quota.Windows.Count -eq 1) 'failed query retains last observation and success time'
    $c.Checkpoint={param($Name) if($Name -eq 'Promoting'){throw 'FixturePromotionInterrupted'}}
    Fails {Invoke-AiCodexUsage $c $one.Id} 'RecoveryRequired'
    Check (Test-AiPending $c) 'interrupted inactive query retains recoverable journal'
    $c.Checkpoint={param($Name)}
    $null=Restore-AiTransaction $c (Read-AiProtected $c 'pending.journal')
    Check (-not (Test-AiPending $c)) 'inactive quota promotion recovers without matching the active account to the queried account'
    Check (Test-AiSameState $before.credential (Get-AiNativeState $c).credential) 'query recovery preserves active native state'
    $record=Read-AiProtected $c ($one.Id+'.record')
    $pending=New-AiJournal $c 'Usage' (Get-AiNativeState $c)
    $pending.QueryId=$one.Id;$pending.QueryRevision=$record.Revision;$pending.QueryOwner='login-one';$pending.QueryStarted=$false
    $null=New-AiCodexLoginHome $c $pending
    Check ((Restore-AiTransaction $c (Read-AiProtected $c 'pending.journal')) -ceq 'Restored') 'query interrupted before credential seeding recovers without a probe credential'
    Check (-not (Test-AiPending $c)) 'unstarted query journal is cleared safely'
    $null=Invoke-AiOperation $c 'Activate' $one.Id
    Check ((Get-AiIdentity $c (Get-AiNativeState $c)).User -ceq 'one') 'switch back uses reconciled native-format record'
    Check ((Get-AiHash ([IO.File]::ReadAllBytes($settings))) -ceq $hash) 'native configuration preserved'
    Check (-not (Test-AiPending $c)) 'completed quota transaction leaves no pending operation'
    $null=Invoke-AiOperation $c 'Remove' $one.Id $true
    Check ((Get-AiIdentity $c (Get-AiNativeState $c)).User -ceq 'one') 'saved removal keeps native login'
    return $script:Count
} $root $PSScriptRoot
$script:Assertions+=$count
$script:CleanupSafe=$true
