$installer=Import-Module (Join-Path $PSScriptRoot '../src/Installation.psm1') -Force -PassThru
$setup=& $installer {
    param($Root,$Tests,$Project)
    . (Join-Path $Tests 'Fixture.ps1');. (Join-Path $Tests 'InstallFixture.ps1')
    $f=New-InstallFixture (Join-Path $Root 'integrated') $Project $Tests
    $null=Invoke-AiInstall $f.C $f.Source
    return $f
} $root $PSScriptRoot ([IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')))
$installed=Join-Path $setup.C.Root 'app'
$accountModule=Import-Module (Join-Path $installed 'src/AiSwitch.psm1') -Force -PassThru
$result=& $accountModule {
    param($Root,$Tests,$InstallRoot)
    . (Join-Path $Tests 'Fixture.ps1')
    $script:Count=0
    function Check($Condition,[string]$Name){$script:Count++;if(-not $Condition){throw ('Assertion failed: '+$Name)}}
    function Fails([scriptblock]$Action,[string]$Code) {
        $caught=$false;try{& $Action|Out-Null}catch{$caught=$_.Exception.Message -eq $Code}
        Check $caught ('Expected refusal '+$Code)
    }
    $retained=@();$contexts=@()
    foreach($provider in @('codex','claude')) {
        $c=New-FixtureContext (Join-Path $Root ('integrated-native-'+$provider)) $provider
        $c.Store=Join-Path $InstallRoot $provider
        $c.PathBoundary={param($Path)
            if(-not [IO.Path]::GetFullPath($Path).StartsWith($Root+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'FixtureEscape'}
        }.GetNewClosure()
        $settings=Join-Path $c.Home 'settings.json';$history=Join-Path $c.Home 'history.jsonl'
        [IO.File]::WriteAllText($settings,'{"theme":"fixture-settings-sentinel"}')
        [IO.File]::WriteAllText($history,'fixture-history-sentinel')
        $settingsBefore=Get-AiHash ([IO.File]::ReadAllBytes($settings));$historyBefore=Get-AiHash ([IO.File]::ReadAllBytes($history))
        Set-FixtureNative $c (New-FixtureSnapshot $c 'one' 'SYNTHETIC-INTEGRATED-PRIVATE')
        $one=Invoke-AiOperation $c 'Save'
        Set-FixtureLogin $c (New-FixtureSnapshot $c 'two' 'SYNTHETIC-INTEGRATED-PRIVATE-TWO') 0 -Child
        $two=Invoke-AiOperation $c 'Add'
        Check ((Get-AiRecords $c).Count -eq 2 -and (Get-AiIdentity $c (Get-AiNativeState $c)).User -eq 'two') 'installed core imports and adds second identity'
        $before=Get-AiNativeState $c
        Set-FixtureLogin $c (New-FixtureSnapshot $c 'third' 'SYNTHETIC-INTEGRATED-PRIVATE-CANCEL') 130 -Child
        Fails {Invoke-AiOperation $c 'Add'} 'LoginCancelled'
        foreach($resource in $c.Resources){Check (Test-AiSameState $before[$resource.Id] (Get-AiNativeState $c)[$resource.Id]) 'cancelled installed login restores native state'}
        $null=Invoke-AiOperation $c 'Activate' $one.Id
        Check ((Get-AiIdentity $c (Get-AiNativeState $c)).User -eq 'one') 'switch back to original identity'
        $before=Get-AiNativeState $c
        Check ((Invoke-AiOperation $c 'Activate' $one.Id).Status -eq 'AlreadyActive') 'already active is verified no-op'
        foreach($resource in $c.Resources){Check (Test-AiSameState $before[$resource.Id] (Get-AiNativeState $c)[$resource.Id]) 'no-op preserves resources'}
        Set-FixtureLogin $c (New-FixtureSnapshot $c 'wrong-user' 'SYNTHETIC-INTEGRATED-PRIVATE-WRONG')
        Fails {Invoke-AiOperation $c 'Reauthenticate' $one.Id} 'IdentityMismatch'
        $c.Login={Stop-Ai 'ReauthenticationRequired'}
        Fails {Invoke-AiOperation $c 'Reauthenticate' $one.Id} 'ReauthenticationRequired'
        Check ((Get-AiRecords $c).Count -eq 2) 'safe reauthentication failures retain both identities'
        $now=[DateTime]'2026-11-25T00:00:00Z';$c.Clock={$now}.GetNewClosure()
        $quotaSource='Codex app-server';if($provider -eq 'claude'){$quotaSource='Claude status line'}
        $windows=@(@{Bucket='synthetic';Window='primary';Minutes=137;Used=30;Reset='2026-11-25T01:00:00Z'})
        Set-AiQuota $c $one.Id $windows $quotaSource
        Set-AiQuota $c $two.Id $windows $quotaSource
        $success=(Read-AiProtected $c ($one.Id+'.record')).Quota.Success
        $now=$now.AddMinutes(7);$c.Clock={$now}.GetNewClosure()
        Set-AiQuota $c $one.Id @() $quotaSource 'UsageQueryFailed'
        $record=Read-AiProtected $c ($one.Id+'.record')
        Check ($record.Quota.Success -ceq $success -and $record.Quota.Windows.Count -eq 1) 'integrated refresh failure preserves cache/time'
        Check ((Read-AiProtected $c ($two.Id+'.record')).Quota.Error -eq '') 'other account quota isolated from failure'
        $formatted=Format-AiQuota $record.Quota $now
        Check ($formatted.Contains('70% remaining') -and $formatted.Contains('UsageQueryFailed')) 'integrated quota displays recorded result and error'
        if($provider -eq 'codex'){Check ($formatted.Contains('Stale')) 'integrated stale Codex label'}
        else {Check ($formatted.Contains('Cached / Last observed')) 'integrated Claude cache label'}
        Check ((Format-AiQuota $record.Quota ([DateTime]'2026-11-25T01:00:00Z')).Contains('Needs refresh')) 'elapsed reset never implies refill'
        $null=Invoke-AiOperation $c 'Activate' $two.Id
        Check ((Get-AiIdentity $c (Get-AiNativeState $c)).User -eq 'two') 'switch forward to second identity'
        $before=Get-AiNativeState $c
        $lock=Enter-AiLock $c
        try {
            $journal=New-AiJournal $c 'Activate' $before
            $target=Read-AiProtected $c ($one.Id+'.record')
            Set-AiNativePlan $c $journal (Get-AiDesiredState $c $target.Snapshot $before)
        } finally {Exit-AiLock $lock}
        Check (Test-AiPending $c) 'installed core detects pending journal'
        Fails {Invoke-AiOperation $c 'Save'} 'RecoveryRequired'
        $lock=Enter-AiLock $c
        try {Check ((Restore-AiTransaction $c (Read-AiProtected $c 'pending.journal')) -eq 'Restored') 'explicit pending-journal recovery restores unverified activation'}
        finally {Exit-AiLock $lock}
        foreach($resource in $c.Resources){Check (Test-AiSameState $before[$resource.Id] (Get-AiNativeState $c)[$resource.Id]) 'pending recovery returns to second identity'}
        $c.Available=$true;$view=Get-AiProviderView $c
        Check ($view.Native.StartsWith('Saved') -and @($view.Items|Where-Object {$_.Kind -eq 'Account'}).Count -eq 2) 'installed picker integrates observed identities and records'
        $null=Invoke-AiOperation $c 'Remove' $two.Id $true
        Check ((Get-AiProviderView $c).Native.StartsWith('Unmanaged')) 'integrated removal leaves native login unmanaged'
        Fails {Set-AiQuota $c $two.Id $windows $quotaSource} 'RecordMissing'
        $retained+=@{Path=(Join-Path $c.Store ($one.Id+'.record'));Hash=(Get-AiHash ([IO.File]::ReadAllBytes((Join-Path $c.Store ($one.Id+'.record')))))}
        Check ((Get-AiHash ([IO.File]::ReadAllBytes($settings))) -ceq $settingsBefore) 'integrated native settings sentinel preserved'
        Check ((Get-AiHash ([IO.File]::ReadAllBytes($history))) -ceq $historyBefore) 'integrated history sentinel preserved'
        $contexts+=@{Context=$c;Before=(Get-AiNativeState $c)}
        # Only encrypted records/journals may retain synthetic credential material.
        foreach($e in [IO.Directory]::GetFiles($c.Store)) {
            $bytes=[IO.File]::ReadAllBytes($e)
            Check (-not [Text.Encoding]::UTF8.GetString($bytes).Contains('SYNTHETIC-INTEGRATED-PRIVATE')) 'protected fixture storage does not expose synthetic credential marker'
        }
    }
    return @{Count=$script:Count;Retained=$retained;Contexts=$contexts}
} $root $PSScriptRoot $setup.C.Root
$script:Assertions+=$result.Count
& $installer {param($Setup) $null=Invoke-AiUninstall $Setup.C $Setup.Manifest} $setup
foreach($record in $result.Retained) {
    Assert ([IO.File]::Exists($record.Path)) 'installed journey account survives uninstall'
    Assert ((Get-FileHash -LiteralPath $record.Path -Algorithm SHA256).Hash.ToLowerInvariant() -ceq $record.Hash) 'retained account ciphertext unchanged'
}
& $accountModule {
    param($Contexts)
    foreach($entry in $Contexts) {
        foreach($resource in $entry.Context.Resources) {
            if(-not (Test-AiSameState $entry.Before[$resource.Id] (Get-AiNativeState $entry.Context)[$resource.Id])){throw 'Assertion failed: uninstall native sentinel preservation'}
        }
    }
} $result.Contexts
$script:Assertions+=4
$script:CleanupSafe=$true
