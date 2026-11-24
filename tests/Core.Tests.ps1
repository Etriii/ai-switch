$module = Import-Module (Join-Path $PSScriptRoot '../src/AiSwitch.psm1') -Force -PassThru
$count = & $module {
    param($Root,$Tests)
    . (Join-Path $Tests 'Fixture.ps1')
    $script:Count=0
    function Check($Condition,[string]$Name) {
        $script:Count++
        if (-not $Condition) { throw ('Assertion failed: '+$Name) }
    }
    function Fails([scriptblock]$Action,[string]$Code) {
        $caught=$false
        try { & $Action | Out-Null } catch { $caught=$_.Exception.Message -eq $Code }
        Check $caught ('Expected refusal '+$Code)
    }
    function Same($C,$Before,[string]$Name) {
        $after=Get-AiNativeState $C
        foreach($r in $C.Resources) { Check (Test-AiSameState $after[$r.Id] $Before[$r.Id]) $Name }
    }
    $marker='SYNTHETIC-PRIVATE-'+[guid]::NewGuid().ToString('N')
    Fails {New-FixtureContext $env:USERPROFILE 'codex'} 'FixtureEscape'
    foreach($provider in @('codex','claude')) {
        $actor=$provider
        Check (Test-AiProviderBusy $provider { @([pscustomobject]@{ProcessName=$actor;Id=$PID}) } { @() }) 'no same-name or own-pid exemption'
        Check (Test-AiProviderBusy $provider { @([pscustomobject]@{ProcessName='node'}) } { @() }) 'unattributed runtime blocks provider-wide'
        Check (Test-AiProviderBusy $provider { throw 'CensusDenied' } { @() }) 'uncertain process census blocks'
        Check (Test-AiProviderBusy $provider { @() } { throw 'CensusDenied' }) 'uncertain service census blocks'
        Check (Test-AiProviderBusy $provider { @() } { @([pscustomobject]@{Name=$actor+'-service';DisplayName='fixture';Status='Running'}) }) 'running service blocks'
        Check (-not (Test-AiProviderBusy $provider { @() } { @([pscustomobject]@{Name=$actor+'-service';DisplayName='fixture';Status='Stopped'}) })) 'stopped service permits'
        Check (-not (Test-AiProviderBusy $provider { @([pscustomobject]@{ProcessName='unrelated'}) } { @() })) 'unrelated process permits'
    }
    foreach($provider in @('codex','claude')) {
        $fixture=Join-Path $Root $provider
        $c=New-FixtureContext $fixture $provider
        $one=New-FixtureSnapshot $c 'user-one' $marker
        $two=New-FixtureSnapshot $c 'user-two' ($marker+'-two')
        $settings=Join-Path $c.Home 'settings.json'
        $history=Join-Path $c.Home 'history.jsonl'
        & $c.PathBoundary $settings; & $c.PathBoundary $history
        [IO.File]::WriteAllText($settings,'settings-sentinel')
        [IO.File]::WriteAllText($history,'history-sentinel')
        $sh=Get-AiHash ([IO.File]::ReadAllBytes($settings)); $hh=Get-AiHash ([IO.File]::ReadAllBytes($history))
        $c.PathBoundary.Invoke($c.Resources[1].Path) | Out-Null
        [IO.File]::WriteAllText($c.Resources[1].Path,'{"theme":"retained","other":{"number":12}}')
        Set-FixtureNative $c $one
        $native=Get-AiNativeState $c
        $a=Invoke-AiOperation $c 'Save'
        Same $c $native 'save is read-only native'
        $dup=Invoke-AiOperation $c 'Save'
        Check ($a.Id -eq $dup.Id) 'duplicate identity reuses opaque id'
        Check ($a.Id -match '^[a-f0-9]{32}$') 'opaque record id'
        Fails { Invoke-AiOperation $c 'Activate' '../escape' } 'InvalidRecordId'
        Fails { Invoke-AiOperation $c 'Activate' ('a'*32) } 'RecordMissing'
        $noOpBefore=Read-AiFile $c (Get-AiProtectedPath $c ($a.Id+'.record'))
        $c.Processes={ $true }
        Check ((Invoke-AiOperation $c 'Activate' $a.Id).Status -eq 'AlreadyActive') 'verified active no-op even when busy'
        Check (Test-AiSameState $noOpBefore (Read-AiFile $c (Get-AiProtectedPath $c ($a.Id+'.record')))) 'no-op does not write records'
        Fails { Invoke-AiOperation $c 'Save' } 'ProviderBusy'
        Fails { Invoke-AiOperation $c 'Remove' $a.Id $true } 'ProviderBusy'
        $c.Processes={ $false }
        Set-FixtureLogin $c $two -Child
        $b=Invoke-AiOperation $c 'Add'
        Check ($a.Id -ne $b.Id) 'second account'
        Check ((Get-AiRecords $c).Count -eq 2) 'two saved accounts'
        $c.Processes={ $true }
        Fails { Invoke-AiOperation $c 'Activate' $a.Id } 'ProviderBusy'
        $c.Processes={ $false }
        $rotation=New-FixtureSnapshot $c 'user-two' ($marker+'-rotated')
        Set-FixtureNative $c $rotation
        Invoke-AiOperation $c 'Activate' $a.Id | Out-Null
        $savedB=Read-AiProtected $c ($b.Id+'.record')
        Check ($savedB.Snapshot.credential.Data -ceq $rotation.credential.Data) 'rotation belongs to observed current identity'
        Invoke-AiOperation $c 'Activate' $b.Id | Out-Null
        Check ((Get-AiNativeState $c).credential.Data -ceq $rotation.credential.Data) 'unknown fields and refresh round-trip byte exact'
        $shared=ConvertFrom-AiJson ([IO.File]::ReadAllText($c.Resources[1].Path))
        Check ($shared.theme -ceq 'retained' -and $shared.other.number -eq 12) 'shared unrelated fields retained'
        Check ($shared.oauthAccount.cacheFuture -ceq 'retain') 'auth cache fields retained'
        $savedA=Read-AiProtected $c ($a.Id+'.record')
        Check (-not $savedA.Snapshot['identity-cache'].ContainsKey('Data')) 'record never snapshots entire shared file'
        $before=Get-AiNativeState $c
        Set-FixtureLogin $c $two 130 -Child
        Fails { Invoke-AiOperation $c 'Reauthenticate' $a.Id } 'LoginCancelled'
        Same $c $before 'cancel rollback'
        Set-FixtureLogin $c $two 17 -Child
        Fails { Invoke-AiOperation $c 'Reauthenticate' $a.Id } 'LoginFailed'
        Same $c $before 'login failure rollback'
        Set-FixtureLogin $c $two
        Fails { Invoke-AiOperation $c 'Reauthenticate' $a.Id } 'IdentityMismatch'
        Same $c $before 'mismatched reauth rollback'
        Check ((Read-AiProtected $c ($a.Id+'.record')).Identity.User -ceq 'user-one') 'mismatch preserves selected record'
        Set-FixtureLogin $c $one
        $reauth=Invoke-AiOperation $c 'Reauthenticate' $a.Id
        Check ($reauth.Id -eq $a.Id) 'selected reauthentication retains identity record'
        Set-FixtureLogin $c $one
        $duplicate=Invoke-AiOperation $c 'Add'
        Check ($duplicate.Id -eq $a.Id -and (Get-AiRecords $c).Count -eq 2) 'Add duplicate reuses record'
        $preserved=Get-AiNativeState $c
        foreach($reason in @('offline','429','quota','old-token')) {
            $c.Login={param($Context,$Journal) throw $reason}.GetNewClosure()
            Fails {Invoke-AiOperation $c 'Reauthenticate' $a.Id} 'OperationFailed'
            Same $c $preserved 'transient or age failure keeps native login'
            Check ((Get-AiRecords $c).Count -eq 2) 'transient failure never deletes records'
        }
        # Native changes need not agree with any saved pointer; no active pointer exists.
        $unmanaged=New-FixtureSnapshot $c 'unmanaged' ($marker+'-unmanaged')
        Set-FixtureNative $c $unmanaged
        $before=Get-AiNativeState $c
        Fails { Invoke-AiOperation $c 'Activate' $b.Id } 'UnmanagedImportRequired'
        Fails { Invoke-AiOperation $c 'Activate' $b.Id $false $false $true } 'UnmanagedWarningRequired'
        Same $c $before 'unmanaged refusal'
        Invoke-AiOperation $c 'Activate' $b.Id $false $true | Out-Null
        Check ((Get-AiRecords $c).Count -eq 3) 'unmanaged import saves before switching'
        $u=Find-AiRecord (Get-AiRecords $c) @{User='unmanaged';Account='account-unmanaged';Workspace='workspace-one'}
        Check ($null -ne $u) 'unmanaged stable identity stored'
        # Stable workspace dimensions distinguish two memberships of the same user/account.
        $workspaceTwo=New-FixtureSnapshot $c 'user-one' ($marker+'-workspace') 'workspace-two'
        Set-FixtureNative $c $workspaceTwo
        $membership=Invoke-AiOperation $c 'Save'
        Check ($membership.Id -ne $a.Id) 'workspace participates in identity'
        Invoke-AiOperation $c 'Activate' $a.Id | Out-Null
        # The current-process home can change without changing saved identities or persistent env.
        $oldHome=$c.Home; $oldResources=$c.Resources
        $homeOverride=Join-Path $fixture 'override'
        [IO.Directory]::CreateDirectory($homeOverride)|Out-Null
        $c.Home=$homeOverride
        $c.Resources=@(@{Id='credential';Kind='File';Path=(Join-Path $homeOverride 'credential.json')},
            @{Id='identity-cache';Kind='JsonFields';Path=(Join-Path $homeOverride 'shared.json');Fields=@('oauthAccount')})
        Invoke-AiOperation $c 'Activate' $a.Id | Out-Null
        Check ((Get-AiIdentity $c (Get-AiNativeState $c)).User -ceq 'user-one') 'disposable home override'
        $c.Home=$oldHome; $c.Resources=$oldResources
        # Every unsupported auth/config mode refuses before touching either native or protected store.
        $before=Get-AiNativeState $c
        foreach($mode in @('key','helper','profile','managed','gateway','cloud','oauth-env','auto','keyring','unknown-backend')) {
            $c.Capability={ Stop-Ai 'UnsupportedBackend' }
            Fails { Invoke-AiOperation $c 'Activate' $b.Id } 'UnsupportedBackend'
            Same $c $before ('unsupported mode '+$mode)
        }
        $c.Capability={}
        # Recheck guard immediately before each native write, after journal creation.
        $c.Checkpoint={param($Name) if($Name -eq 'Writing'){$script:LateBusy=$true}}
        $script:LateBusy=$false; $c.Processes={ $script:LateBusy }
        Fails { Invoke-AiOperation $c 'Activate' $b.Id } 'RecoveryRequired'
        Same $c $before 'last-moment process refusal'
        $c.Processes={ $false }; $c.Checkpoint={param($Name)}
        $lock=Enter-AiLock $c
        try { Check ((Restore-AiTransaction $c (Read-AiProtected $c 'pending.journal')) -eq 'Restored') 'recover guard refusal' }
        finally {Exit-AiLock $lock}
        # Failure after first of two native resource writes rolls back both resources exactly.
        $c.BeforeWrite={param($Path) if($Path -eq $oldResources[1].Path){throw 'DeniedWrite'}}.GetNewClosure()
        Fails { Invoke-AiOperation $c 'Activate' $b.Id } 'RecoveryRequired'
        Check (Test-AiPending $c) 'denied rollback retains protected evidence'
        $c.BeforeWrite={param($Path)}
        $lock=Enter-AiLock $c
        try { Restore-AiTransaction $c (Read-AiProtected $c 'pending.journal') | Out-Null } finally {Exit-AiLock $lock}
        Same $c $before 'partial multi-resource recovery'
        $unknown=Join-Path $c.Store 'unknown-directory'
        & $c.PathBoundary $unknown;[IO.Directory]::CreateDirectory($unknown)|Out-Null
        Fails {Invoke-AiOperation $c 'Save'} 'UnknownStoreEntry'
        [IO.Directory]::Delete($unknown)
        # Simulated verification failure automatically rolls back without a pending journal.
        $observe=$c.Observe; $verify=@{Fail=$false}
        $c.Checkpoint={param($Name) if($Name -eq 'Wrote-identity-cache'){$verify.Fail=$true}}.GetNewClosure()
        $c.Observe={param($States) $i=& $observe $States; if($verify.Fail){throw 'IdentityUnverified'};return $i}.GetNewClosure()
        Fails { Invoke-AiOperation $c 'Activate' $b.Id } 'IdentityUnverified'
        $c.Observe=$observe; $c.Checkpoint={param($Name)}
        Same $c $before 'post-activation verify failure'
        Check (-not (Test-AiPending $c)) 'rollback cleans journal'
        # Store errors are fail-closed, including corruption in an unselected record.
        $recordPath=Get-AiProtectedPath $c ($b.Id+'.record')
        $good=Read-AiFile $c $recordPath
        [IO.File]::WriteAllBytes($recordPath,[byte[]](1,2,3))
        Fails { Invoke-AiOperation $c 'Activate' $a.Id } 'ProtectedReadFailed'
        [IO.File]::WriteAllBytes($recordPath,[Convert]::FromBase64String($good.Data))
        $r=Read-AiProtected $c ($b.Id+'.record');$r.Snapshot.credential.Data='invalid-base64'
        Write-AiProtected $c ($b.Id+'.record') $r
        Fails {Invoke-AiOperation $c 'Save'} 'InvalidSnapshot'
        [IO.File]::WriteAllBytes($recordPath,[Convert]::FromBase64String($good.Data))
        $r=Read-AiProtected $c ($b.Id+'.record'); $r.Schema=99
        Write-AiProtected $c ($b.Id+'.record') $r
        Fails { Invoke-AiOperation $c 'Activate' $a.Id } 'ProtectedReadFailed'
        [IO.File]::WriteAllBytes($recordPath,[Convert]::FromBase64String($good.Data))
        $unprotect=$c.Unprotect; $c.Unprotect={param($Bytes) throw 'SyntheticDpapiFailure'}
        Fails { Invoke-AiOperation $c 'Save' } 'ProtectedReadFailed'
        $c.Unprotect=$unprotect
        $protect=$c.Protect; $c.Protect={param($Bytes) throw $marker}.GetNewClosure()
        Fails { Invoke-AiOperation $c 'Save' } 'ProtectedWriteFailed'
        $c.Protect=$protect
        Same $c $before 'DPAPI failures preserve native'
        $c.BeforeWrite={param($Path) if($Path -like '*.record'){throw 'SyntheticAccessDenied'}}
        Fails { Invoke-AiOperation $c 'Save' } 'ProtectedWriteFailed'
        $c.BeforeWrite={param($Path)}
        # Real Windows DPAPI round trip and actual ACL checks on all app-owned copies.
        $p=[Text.Encoding]::UTF8.GetBytes($marker)
        $encrypted=& $c.Protect $p
        Check (-not [Text.Encoding]::UTF8.GetString($encrypted).Contains($marker)) 'real DPAPI hides marker'
        Check ([Text.Encoding]::UTF8.GetString((& $c.Unprotect $encrypted)) -ceq $marker) 'real DPAPI round trip'
        Assert-AiPrivateAcl $c $c.Store; Check $true 'actual directory ACL'
        foreach($path in [IO.Directory]::GetFiles($c.Store)) { Assert-AiPrivateAcl $c $path; Check $true 'actual protected artifact ACL' }
        # No hard cap. Identical display names never determine IDs or ownership.
        foreach($n in 1..35) {
            Set-FixtureNative $c (New-FixtureSnapshot $c ('many-'+$n) ($marker+'-'+$n))
            $state=Get-AiNativeState $c
            $seed=New-AiPromotion $c $null (Get-AiIdentity $c $state) (Get-AiSnapshot $c $state) ([guid]::NewGuid().ToString('N'))
            Write-AiProtected $c ($seed.Record.Id+'.record') $seed.Record
        }
        Check ((Get-AiRecords $c).Count -eq 39) 'uncapped saved records beyond screen size'
        Invoke-AiOperation $c 'Activate' $a.Id | Out-Null
        $before=Get-AiNativeState $c
        Fails { Invoke-AiOperation $c 'Remove' $b.Id } 'ConfirmationRequired'
        $stale=New-AiPromotion $c (Read-AiProtected $c ($b.Id+'.record')) $savedB.Identity $savedB.Snapshot ([guid]::NewGuid().ToString('N'))
        $c.Processes={ $true }
        Invoke-AiOperation $c 'Remove' $b.Id $true | Out-Null
        $c.Processes={ $false }
        Same $c $before 'inactive removal never logs out'
        $j=New-AiJournal $c 'test-delayed-write' $before
        $j.Promotions=@($stale); $j.Identity=Get-AiIdentity $c $before; $j.Phase='NativeVerified'
        Write-AiProtected $c 'pending.journal' $j
        Fails { Complete-AiPromotions $c $j } 'RecordConflict'
        Check (-not [IO.File]::Exists((Get-AiProtectedPath $c ($b.Id+'.record')))) 'delayed write cannot resurrect removed record'
        # The fabricated delayed journal is test evidence, discarded only after its refusal is asserted.
        Remove-AiJournal $c
        Invoke-AiOperation $c 'Remove' $a.Id $true | Out-Null
        Same $c $before 'active removal leaves native unmanaged'
        Check ($null -eq (Find-AiRecord (Get-AiRecords $c) (Get-AiIdentity $c $before))) 'active becomes unmanaged'
        Check ((Get-AiHash ([IO.File]::ReadAllBytes($settings))) -ceq $sh) 'settings byte-identical after all paths'
        Check ((Get-AiHash ([IO.File]::ReadAllBytes($history))) -ceq $hh) 'history byte-identical after all paths'
        foreach($path in [IO.Directory]::GetFiles($c.Store)) {
            Check (-not [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($path)).Contains($marker)) 'no marker in protected artifacts'
        }
    }
    . (Join-Path $Tests 'Recovery.Tests.ps1')
    . (Join-Path $Tests 'Foundation.Tests.ps1')
    # Production adapter gates do not inspect credential contents or create stores.
    Fails { Invoke-AiAccountOperation -Provider codex -Action Save } 'NativeCodexUnverified'
    Fails { Invoke-AiAccountOperation -Provider claude -Action Save } 'NativeClaudeUnverified'
    Check (-not (Get-AiProviderCapability codex).NativeSupported) 'Codex native blocked'
    Check (-not (Get-AiProviderCapability claude).NativeSupported) 'Claude native blocked'
    return $script:Count
} $root $PSScriptRoot
$script:Assertions += $count
$script:CleanupSafe=$true
