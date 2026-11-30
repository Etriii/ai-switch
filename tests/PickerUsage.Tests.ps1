$module=Import-Module (Join-Path $PSScriptRoot '../src/AiSwitch.psm1') -Force -PassThru
$count=& $module {
    param($Root,$Tests)
    . (Join-Path $Tests 'Fixture.ps1')
    $script:Count=0
    function Check($Condition,[string]$Name){$script:Count++;if(-not $Condition){throw ('Assertion failed: '+$Name)}}
    function Fails([scriptblock]$Action,[string]$Code) {
        $caught=$false;try {& $Action|Out-Null} catch {$caught=$_.Exception.Message -eq $Code}
        Check $caught ('Expected refusal '+$Code)
    }
    function New-Keys($Keys) {
        $q=New-Object 'Collections.Generic.Queue[string]';foreach($k in $Keys){$q.Enqueue($k)}
        $state=@{Begin=0;End=0;Frames=New-Object Collections.ArrayList;Keys=$q}
        return @{State=$state;Begin={$state.Begin++}.GetNewClosure();End={$state.End++}.GetNewClosure();
            Size={@{Width=100;Height=24}};Draw={param($Lines) $null=$state.Frames.Add($Lines)}.GetNewClosure();
            Read={if($state.Keys.Count -eq 0){throw 'FixtureKeysExhausted'};return $state.Keys.Dequeue()}.GetNewClosure()}
    }
    function Get-Settings($C) {
        return ConvertFrom-AiJson ([IO.File]::ReadAllText($C.Resources[1].Path))
    }
    foreach($provider in @('codex','claude')) {
        $c=New-FixtureContext (Join-Path $Root ('picker-'+$provider)) $provider;$c.Available=$true
        $v=Get-AiProviderView $c
        Check ($v.Native -eq 'Signed out') 'observation proves signed out'
        $a=New-FixtureSnapshot $c 'one' 'fixture-secret'
        Set-FixtureNative $c $a
        Check ((Get-AiProviderView $c).Native.StartsWith('Unmanaged')) 'unmanaged native observation'
        $one=Invoke-AiOperation $c 'Save'
        Set-FixtureNative $c (New-FixtureSnapshot $c 'two' 'fixture-secret')
        $two=Invoke-AiOperation $c 'Save'
        $c.SelectedId=$one.Id
        $v=Get-AiProviderView $c
        $active=@($v.Items|Where-Object {$_.Kind -eq 'Account' -and $_.Label.StartsWith('*')})
        Check ($active.Count -eq 1 -and $active[0].Id -eq $two.Id) 'native identity beats pointer'
        Check (@($v.Items|Where-Object {$_.Kind -eq 'Account'}).Count -eq 2) 'duplicate labels distinct IDs'
        $keys=New-Keys @('Enter','Esc')
        Check ((Invoke-AiPicker $keys {param($P) $c}.GetNewClosure() $provider) -eq 0) 'picker activation integrates core'
        Check ($keys.State.End -ge 1) 'terminal state restored after account action'
        $keys=New-Keys @('Cancel')
        Check ((Invoke-AiPicker $keys {param($P) $c}.GetNewClosure() $provider) -eq 130) 'Ctrl+C returns 130'
        Check ($keys.State.End -eq 1) 'cancel restores terminal'
        $c.Available=$false
        Check (((Get-AiProviderView $c).Header -join ' ').Contains('executable missing')) 'missing provider useful header'
        $keys=New-Keys @('Esc')
        Check ((Invoke-AiPicker $keys {param($P) $c}.GetNewClosure()) -eq 0) 'root Esc clean exit'
        $keys=New-Keys @('Down','Enter')
        Check (Confirm-AiMenu $keys @('Local-only removal')) 'explicit confirm selection'
        $keys=New-Keys @('Enter')
        Check (-not (Confirm-AiMenu $keys @('Local-only removal'))) 'confirmation defaults cancel'
        $keys=New-Keys @('Esc')
        Check ($null -eq (Select-AiAccount $keys $c 'Remove one')) 'remove selector cancel'
        $now=[DateTime]'2026-11-25T00:00:00Z';$c.Clock={$now}.GetNewClosure()
        $windows=@(@{Bucket='returned';Window='primary';Minutes=91;Used=20;Reset='2026-11-25T01:00:00Z'})
        Set-AiQuota $c $one.Id $windows 'Codex app-server'
        $r=Read-AiProtected $c ($one.Id+'.record');$success=$r.Quota.Success
        $null=Invoke-AiOperation $c 'Save'
        Check ((Read-AiProtected $c ($one.Id+'.record')).Quota.Success -eq $success) 'reconciliation preserves quota on other record'
        $now=$now.AddMinutes(6);$c.Clock={$now}.GetNewClosure()
        Set-AiQuota $c $one.Id @() 'Codex app-server' 'UsageQueryFailed'
        $r=Read-AiProtected $c ($one.Id+'.record')
        Check ($r.Quota.Success -eq $success -and $r.Quota.Windows.Count -eq 1) 'failed query keeps prior successful data/time'
        $text=Format-AiQuota $r.Quota $now ([TimeZoneInfo]::FindSystemTimeZoneById('Singapore Standard Time'))
        Check ($text.Contains('80% remaining') -and $text.Contains('91 min')) 'actual percent duration'
        Check ($text.Contains('09:00') -and $text.Contains('Stale') -and $text.Contains('UsageQueryFailed')) 'local reset stale error'
        $text=Format-AiQuota $r.Quota ([DateTime]'2026-11-25T01:00:00Z')
        Check ($text.Contains('Needs refresh') -and -not $text.Contains('80% remaining')) 'at reset never implies renewed quota'
        Set-AiQuota $c $one.Id $windows 'Claude status line'
        $before=(Read-AiProtected $c ($one.Id+'.record')).Quota.Success
        $now=$now.AddMinutes(1);$c.Clock={$now}.GetNewClosure()
        Set-AiQuota $c $one.Id $windows 'Claude status line'
        $r=Read-AiProtected $c ($one.Id+'.record')
        Check ($r.Quota.Success -eq $before -and $r.Quota.Attempt -ne $before) 'duplicate Claude callback not fresh'
        $same=@(@{Reset=$windows[0].Reset;Used=20;Window='primary';Minutes=91;Bucket='returned'})
        Check (Test-AiQuotaWindows $windows $same) 'identical values independent of JSON property order'
        Check ((Format-AiQuota $r.Quota $now).Contains('Cached / Last observed')) 'Claude always cached'
        Invoke-AiOperation $c 'Activate' $one.Id|Out-Null
        Invoke-AiOperation $c 'Save'|Out-Null
        Check ((Read-AiProtected $c ($one.Id+'.record')).ContainsKey('Quota')) 'save/promotion preserves quota'
        Invoke-AiOperation $c 'Remove' $one.Id $true|Out-Null
        Fails {Set-AiQuota $c $one.Id $windows 'Claude status line'} 'RecordMissing'
        Check ((Get-AiProviderView $c).Native.StartsWith('Unmanaged')) 'remove active leaves unmanaged native identity'
    }
    $items=@();foreach($i in 1..300){$items+=@{Kind='Account';Label=('same ['+$i+']');Detail=''}}
    $blocked=New-FixtureContext (Join-Path $Root 'picker-blocked') 'codex';$blocked.Available=$true
    Set-FixtureNative $blocked (New-FixtureSnapshot $blocked 'blocked' 'synthetic-preserved')
    $blockedBefore=Get-AiNativeState $blocked
    $blocked.Capability={Stop-Ai 'UnsupportedBackend' 'CustomProvider'}
    $view=Get-AiProviderView $blocked
    Check (($view.Items.Kind -join ',') -eq 'Explain,Retry,Back') 'blocked backend offers setup retry and back only'
    Check (($view.Header -join ' ').Contains('custom provider')) 'blocked screen explains the actual configuration issue'
    $keys=New-Keys @('Refresh','Enter','Esc','Down','Enter','Esc')
    Check ((Invoke-AiPicker $keys {param($P) $blocked}.GetNewClosure() 'codex') -eq 0) 'setup read return and retry work without attempting mutation'
    Check (($keys.State.Frames|ForEach-Object {$_ -join ' '}) -match 'model_provider = "openai"') 'setup view shows actionable OpenAI settings'
    foreach($resource in $blocked.Resources){Check (Test-AiSameState $blockedBefore[$resource.Id] (Get-AiNativeState $blocked)[$resource.Id]) 'blocked navigation preserves native state'}
    Check (-not [IO.Directory]::Exists($blocked.Store)) 'blocked navigation creates no saved-account store'
    $keys=New-Keys @('End','Enter')
    $r=Read-AiMenu $keys @('Choose') $items
    Check ($r.Index -eq 299) 'End reaches the last account'
    $keys=New-Keys @('End','Home','Enter')
    Check ((Read-AiMenu $keys @('Choose') $items).Index -eq 0) 'Home returns to first account'
    $keys=New-Keys @('Down','End','Esc')
    $keys.Size={@{Width=32;Height=8}}
    Show-AiMessage $keys @('A readable error',('long explanation '*30),'FINAL RECOVERY STEP') 'Action unavailable'
    $lastFrame=$keys.State.Frames[$keys.State.Frames.Count-1]
    Check (($lastFrame -join ' ').Contains('FINAL RECOVERY STEP')) 'message scrolling reaches final instruction'
    Check (@($lastFrame|Where-Object {$_ -like '> *' -or $_ -like '*Accounts/actions*' -or $_ -like '*R usage*'}).Count -eq 0) 'message is readable text without selectable action rows or refresh hints'
    Check ($lastFrame.Count -lt 8 -and @($lastFrame|Where-Object {$_.Length -ge 32}).Count -eq 0) 'message fits narrow viewport'
    $keys=New-Keys @('Cancel')
    Fails {Show-AiMessage $keys @('Error') 'Action unavailable'} 'UserCancelled'
    $keys=New-Keys @('Details','Esc','Enter')
    $detailItems=@(@{Kind='Account';Label='Account';Detail='Usage: Unknown | Previous error retained'})
    Check ((Read-AiMenu $keys @('Accounts') $detailItems).Kind -eq 'Select') 'usage details returns to account selection'
    Check (($keys.State.Frames|ForEach-Object {$_ -join ' '}) -match 'Previous error retained') 'usage reader retains full account detail'
    $safeError=[InvalidOperationException]::new('PRIVATE-SENTINEL')
    Check (-not ((Get-AiErrorMessage $safeError) -join ' ').Contains('PRIVATE-SENTINEL')) 'unknown error details never expose raw diagnostics'
    $c=New-FixtureContext (Join-Path $Root 'menu-actions') 'codex';$c.Available=$true
    Set-FixtureNative $c (New-FixtureSnapshot $c 'one' 'synthetic-picker-login');$null=Invoke-AiOperation $c 'Save'
    Set-FixtureLogin $c (New-FixtureSnapshot $c 'two' 'synthetic-picker-login')
    $keys=New-Keys @()
    $result=Invoke-AiPickerOperation $keys $c 'Add'
    Check ($result.Status -eq 'Activated' -and $keys.State.End -eq 1 -and $keys.State.Begin -eq 1) 'login alone yields and restores terminal IO'
    $before=Get-AiNativeState $c
    $keys=New-Keys @('Down','Down','Down','Enter','Enter','Down','Enter','Esc')
    Check ((Invoke-AiPicker $keys {param($P) $c}.GetNewClosure() 'codex') -eq 0) 'picker single removal completes'
    Check ((Get-AiRecords $c).Count -eq 1) 'picker removes exactly one confirmed saved account'
    foreach($resource in $c.Resources){Check (Test-AiSameState $before[$resource.Id] (Get-AiNativeState $c)[$resource.Id]) 'picker local removal preserves native state'}
    $frames=$keys.State.Frames|ForEach-Object {$_ -join ' '}
    Check (($frames -join ' ').Contains('Native login remains; no logout/revocation.')) 'local consequences shown before confirmation'
    $keys=New-Keys (@('Down')*299+@('Refresh'))
    $r=Read-AiMenu $keys @('home') $items 0 $true
    Check ($r.Index -eq 299 -and $r.Kind -eq 'Refresh') 'uncapped list navigation and R'
    Check (($keys.State.Frames[$keys.State.Frames.Count-1] -join ' ').Contains('same [300]')) 'scroll selected account into viewport'
    foreach($size in @(@(20,8),@(40,12),@(120,30))) {
        $frame=Get-AiMenuFrame @('home') $items 299 $size[0] $size[1]
        Check ($frame.Count -lt $size[1]) 'resize frame stays within viewport height'
        Check (@($frame|Where-Object {$_.Length -ge $size[0]}).Count -eq 0) 'resize frame does not wrap past viewport width'
        Check (($frame -join ' ').Contains('same [300]')) 'selected account visible after resize'
    }
    $keys=New-Keys @();$keys.Draw={param($Lines) throw 'InjectedDrawFailure'}
    Check ((Invoke-AiPicker $keys {} 'codex') -eq 1 -and $keys.State.End -eq 1) 'cleanup on rendering/observation exception'
    Check ((ConvertTo-AiDisplay ("safe"+[char]27+"[31m"+[char]0x202e)).IndexOf([char]27) -lt 0) 'terminal injection removed'
    foreach($bad in @(-1,101,'50',$true,[double]::NaN,[double]::PositiveInfinity,$null)) {
        Check ($null -eq (ConvertTo-AiPercent $bad)) 'invalid usage remains unknown'
    }
    Check ((ConvertTo-AiPercent 0) -eq 0 -and (ConvertTo-AiPercent 100) -eq 100) 'valid boundary percentages'
    $w=ConvertTo-AiCodexWindows @{rateLimitsByLimitId=@{
        'alpha'=@{primary=@{usedPercent=10;windowDurationMins=17;resetsAt=1795568400};secondary=@{usedPercent='90';resetsAt=$null}};
        'beta'=@{primary=@{usedPercent=100;windowDurationMins=999}}}}
    Check ($w.Count -eq 3 -and $w[0].Minutes -eq 17 -and $w[1].Used -eq $null) 'all returned buckets/windows valid fields only'
    Check ((ConvertTo-AiCodexWindows @{}).Count -eq 0) 'missing quota windows unknown'
    Check ((Format-AiQuota $null) -eq 'Unknown') 'no observation unknown'
    Check ((Format-AiQuota @{}).Contains('Unknown')) 'malformed cache cannot disable picker'
    $projected=ConvertTo-AiQuotaWindows @(@{Bucket='test';Window='primary';Used='bad';Minutes='90';Reset='bad';raw='PRIVATE-SENTINEL'})
    Check ($projected[0].Used -eq $null -and $projected[0].Reset -eq $null -and $projected[0].Minutes -eq $null) 'malformed normalized fields stay unknown'
    Check (-not ($projected|ConvertTo-Json).Contains('PRIVATE-SENTINEL')) 'cache normalization drops non-quota fields'
    foreach($value in @([double]::NaN,[double]::PositiveInfinity,1.5,'1795568400')) {Check ($null -eq (ConvertTo-AiReset $value)) 'invalid reset remains unknown'}
    $text='{"session_id":"fixture-session","rate_limits":{"five_hour":{"used_percentage":12.5,"resets_at":1795568400},"spend_limit":{"used_percentage":1}},"access_token":"SYNTHETIC-DO-NOT-LOG","transcript_path":"private"}'
    $sample=Read-AiClaudeProjection $text
    Check ($sample.Keys.Count -eq 2 -and $sample.Windows.Count -eq 1) 'approved Claude session/quota fields only'
    Check (-not ($sample|ConvertTo-Json -Depth 8).Contains('SYNTHETIC')) 'projection drops payload secrets'
    foreach($payload in @($text,'{"session_id":"old-session"}','{"session_id":"new-session"}')) {
        Check ((Invoke-AiClaudeCollector ([IO.StringReader]::new($payload))) -eq 'Skipped: ClaudeProvenanceUnverified') 'never bind unproven session to current account/home/pointer'
    }
    Check ((Invoke-AiClaudeCollector ([IO.StringReader]::new(('x'*65537)))) -eq 'Skipped: CollectorOversized') 'bounded oversized callback'
    foreach($bad in @('{','{}','{"session_id":"../escape"}','{"session_id":12}')) {
        Check ((Invoke-AiClaudeCollector ([IO.StringReader]::new($bad))) -eq 'Skipped: CollectorInvalid') 'invalid/partial callback skipped'
    }
    $c=New-FixtureContext (Join-Path $Root 'protocol') 'codex'
    Set-FixtureNative $c (New-FixtureSnapshot $c 'native-preserved' 'synthetic-protocol-private')
    $before=Get-AiNativeState $c
    foreach($case in @(@('ok',''),@('notifications',''),@('signedout','SignedOut'),@('error','UsageQueryFailed'),@('closed','ProtocolClosed'),
        @('malformed','UsageQueryFailed'),@('id','ProtocolInvalid'),@('stringid','ProtocolInvalid'),@('oversized','ProtocolOversized'),@('timeout','ProtocolTimeout'))) {
        $si=New-FixtureProcessInfo $c
        $si.Arguments='-NoProfile -ExecutionPolicy Bypass -File "'+(Join-Path $Tests 'fake-server.ps1')+'" '+$case[0]
        if($case[1]){$deadline=5000;if($case[0] -eq 'timeout'){$deadline=1200};Fails {Invoke-AiCodexRead $si $deadline} $case[1]}
        else {$r=Invoke-AiCodexRead $si 4000;Check ($r.Limits.accountId -eq 'fixture-account') 'supported protocol initialization/account/limits'}
        foreach($resource in $c.Resources){Check (Test-AiSameState $before[$resource.Id] (Get-AiNativeState $c)[$resource.Id]) 'protocol paths preserve synthetic native credentials'}
    }
    $si=New-FixtureProcessInfo $c
    $si.RedirectStandardInput=$true;$si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
    $si.EnvironmentVariables['PATH']='';$si.WorkingDirectory=$c.Home
    $si.Arguments='-NoProfile -ExecutionPolicy Bypass -File "'+(Join-Path $Tests '../src/claude-collector.ps1')+'"'
    $child=[Diagnostics.Process]::Start($si)
    try {
        $child.StandardInput.Write($text);$child.StandardInput.Close()
        $stdout=$child.StandardOutput.ReadToEndAsync();$stderr=$child.StandardError.ReadToEndAsync()
        Check ($child.WaitForExit(8000)) 'bounded collector callback process'
        Check ($child.ExitCode -eq 0 -and $stdout.Result -eq '' -and $stderr.Result -eq '') 'callback silent with synthetic payload and unavailable providers'
        Check (-not [IO.Directory]::Exists($c.Store)) 'blocked callback opens no store/cache'
    } finally {if(-not $child.HasExited){$child.Kill()};$child.Dispose()}
    $c=New-FixtureContext (Join-Path $Root 'settings') 'claude';$c.CollectionCapability={}
    $path=$c.Resources[1].Path
    [IO.File]::WriteAllText($path,'{"theme":"dark"}')
    $command='powershell.exe -File "C:\fixture path\collector.ps1"'
    Set-AiCollectorSetting $c $path $command $true
    Check ((Get-Settings $c).statusLine.command -ceq $command) 'enable exact command with spaces'
    Check ((Get-AiCollectorOwnership $c) -eq 'Owned') 'ownership checks current setting'
    Check ((Get-Settings $c).theme -eq 'dark') 'enable unrelated settings preserved'
    $map=Get-Settings $c;$map.font=14;[IO.File]::WriteAllText($path,($map|ConvertTo-Json -Depth 8))
    Set-AiCollectorSetting $c $path $command $false
    Check (-not (Get-Settings $c).ContainsKey('statusLine') -and (Get-Settings $c).font -eq 14) 'disable conditional restore preserves later unrelated edits'
    [IO.File]::WriteAllText($path,'{"statusLine":{"type":"command","command":"existing command"}}')
    $hash=(Read-AiFile $c $path).Hash
    Fails {Set-AiCollectorSetting $c $path $command $true} 'CollectorExistingCommand'
    Check ((Read-AiFile $c $path).Hash -eq $hash) 'existing command byte-identical; no input/output/context altered'
    [IO.File]::WriteAllText($path,'{}');Set-AiCollectorSetting $c $path $command $true
    [IO.File]::WriteAllText($path,'{"statusLine":{"type":"command","command":"edited"}}')
    Fails {Set-AiCollectorSetting $c $path $command $false} 'CollectorOwnershipConflict'
    Check ((Get-AiCollectorOwnership $c) -eq 'Conflict') 'edited command no longer owned'
    Check ((Get-Settings $c).statusLine.command -eq 'edited') 'never overwrite later user edit'
    $c=New-FixtureContext (Join-Path $Root 'settings-race') 'claude';$c.CollectionCapability={};$path=$c.Resources[1].Path
    [IO.File]::WriteAllText($path,'{}')
    $c.BeforeWrite={param($Path) if($Path.EndsWith('shared.json')){[IO.File]::WriteAllText($Path,'{"external":true}')}}
    Fails {Set-AiCollectorSetting $c $path $command $true} 'ExternalConflict'
    Check ((Get-Settings $c).external) 'concurrent config edit preserved'
    $c.BeforeWrite={param($Path)}
    Set-AiCollectorSetting $c $path $command $false
    Check ((Get-AiCollectorOwnership $c) -eq 'Absent') 'failed enable with absent key safely clears prepared receipt'
    Set-AiCollectorSetting $c $path $command $true
    $c.BeforeWrite={param($Path) if($Path.EndsWith('shared.json')){throw 'InjectedDenied'}}
    $failed=$false;try{Set-AiCollectorSetting $c $path $command $false}catch{$failed=$true}
    Check ($failed -and (Get-AiCollectorOwnership $c) -eq 'Owned') 'failed disable retains key and receipt'
    $c.BeforeWrite={param($Path)};Set-AiCollectorSetting $c $path $command $false
    Check ((Get-Settings $c).external) 'disable retry retains unrelated value'
    $c.CollectionCapability={Stop-Ai 'CollectorOwnershipConflict'}
    $hash=(Read-AiFile $c $path).Hash
    Fails {Set-AiCollectorSetting $c $path $command $true} 'CollectorOwnershipConflict'
    Check ((Read-AiFile $c $path).Hash -eq $hash) 'override capability refusal precedes config write'
    $c=New-FixtureContext (Join-Path $Root 'missing-settings') 'claude';$c.CollectionCapability={};$path=$c.Resources[1].Path
    Set-AiCollectorSetting $c $path $command $true;Set-AiCollectorSetting $c $path $command $false
    Check (-not (Get-Settings $c).ContainsKey('statusLine')) 'original absent key restored when file originally absent'
    Set-AiCollectorSetting $c $path $command $true
    $hash=(Read-AiFile $c $path).Hash
    $c.BeforeWrite={param($Path) if($Path.EndsWith('shared.json')){throw 'SyntheticWriteFailure'}}
    Fails {Set-AiCollectorSetting $c $path $command $false} 'SyntheticWriteFailure'
    Check ((Read-AiFile $c $path).Hash -eq $hash -and (Get-AiCollectorOwnership $c) -eq 'Owned') 'disable failure preserves key and ownership for retry'
    $c.BeforeWrite={param($Path)};Set-AiCollectorSetting $c $path $command $false
    $native=New-AiNativeContext 'claude'
    Fails {Set-AiCollectorSetting $native $path $command $true} 'ClaudeProvenanceUnverified'
    Check ((Get-AiCollectorPreview $native).Count -eq 5) 'precise settings value and files preview'
    $v=Get-AiProviderView ($native+@{Available=$true})
    Check ($v.Native -eq 'Unknown' -and $v.Reason -eq 'NativeClaudeUnverified') 'unsupported native never pretends signed out'
    Check ($v.Items.Count -eq 1 -and $v.Items[0].Kind -eq 'Back') 'deferred provider offers no unsupported actions'
    Check (($v.Header -join ' ').Contains('/usage')) 'deferred provider supplies native usage guidance'
    $c=New-FixtureContext (Join-Path $Root 'quota-lock') 'claude'
    Set-FixtureNative $c (New-FixtureSnapshot $c 'lock-account' 'synthetic-lock-private')
    $saved=Invoke-AiOperation $c 'Save';$before=Read-AiFile $c (Get-AiProtectedPath $c ($saved.Id+'.record'))
    $si=New-FixtureProcessInfo $c
    $si.Arguments='-NoProfile -ExecutionPolicy Bypass -File "'+(Join-Path $Tests 'worker.ps1')+'" -Root "'+(Split-Path $c.Home -Parent)+'" -Provider claude -Mode Lock'
    $worker=[Diagnostics.Process]::Start($si)
    try {
        $ready=Join-Path (Split-Path $c.Home -Parent) 'ready.signal';$deadline=[DateTime]::UtcNow.AddSeconds(8)
        while(-not [IO.File]::Exists($ready) -and [DateTime]::UtcNow -lt $deadline){Start-Sleep -Milliseconds 20}
        Check ([IO.File]::Exists($ready)) 'disposable cache lock actor ready'
        Fails {Set-AiQuota $c $saved.Id @() 'Claude status line'} 'ProviderLocked'
        Check (Test-AiSameState $before (Read-AiFile $c (Get-AiProtectedPath $c ($saved.Id+'.record')))) 'cache lock contention preserves saved record'
        Check ((Invoke-AiClaudeCollector ([IO.StringReader]::new($text))) -eq 'Skipped: ClaudeProvenanceUnverified') 'unattributed callback skips without waiting for account lock'
        $release=Join-Path (Split-Path $c.Home -Parent) 'release.signal';& $c.PathBoundary $release
        [IO.File]::WriteAllText($release,'release')
        Check ($worker.WaitForExit(8000) -and $worker.ExitCode -eq 0) 'cache lock actor exits normally'
    } finally {if(-not $worker.HasExited){$worker.Kill()};$worker.Dispose()}
    return $script:Count
} $root $PSScriptRoot
$script:Assertions+=$count
$script:CleanupSafe=$true
