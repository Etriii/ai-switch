function Start-FixtureWorker($C,[string]$Mode,[string]$Checkpoint='Prepared',[string]$Target='') {
    $signal=Join-Path ([IO.Path]::GetDirectoryName($C.Home)) 'ready.signal'
    & $c.PathBoundary $signal
    if([IO.File]::Exists($signal)){[IO.File]::Delete($signal)}
    $si=New-FixtureProcessInfo $C
    $si.Arguments='-NoProfile -ExecutionPolicy Bypass -File "'+(Join-Path $Tests 'worker.ps1')+'" -Root "'+
        [IO.Path]::GetDirectoryName($C.Home)+'" -Provider '+$C.Provider+' -Mode '+$Mode+' -Checkpoint '+$Checkpoint
    if($Target){$si.Arguments+=' -Target '+$Target}
    $p=[Diagnostics.Process]::Start($si)
    $deadline=[DateTime]::UtcNow.AddSeconds(15)
    while(-not [IO.File]::Exists($signal) -and -not $p.HasExited -and [DateTime]::UtcNow -lt $deadline){Start-Sleep -Milliseconds 20}
    if(-not [IO.File]::Exists($signal)) {
        if(-not $p.HasExited){$p.Kill();$p.WaitForExit()}
        $p.Dispose(); throw 'Assertion failed: disposable worker handshake'
    }
    return $p
}

foreach($provider in @('codex','claude')) {
    $c=New-FixtureContext (Join-Path $Root ('absence-'+$provider)) $provider
    $one=New-FixtureSnapshot $c 'one' $marker
    $empty=Get-AiSnapshot $c (Get-AiNativeState $c)
    $emptyPlan=Get-AiDesiredState $c $empty (Get-AiNativeState $c)
    foreach($r in $c.Resources) {
        Check (-not $emptyPlan[$r.Id].Exists -and $emptyPlan[$r.Id].Data -eq '' -and $emptyPlan[$r.Id].Acl -eq '') 'absent-state plan is canonical'
    }
    Set-FixtureLogin $c $one 130 -Child
    Fails {Invoke-AiOperation $c 'Save'} 'SignedOut'
    $absent=Get-AiNativeState $c
    Fails {Invoke-AiOperation $c 'Add'} 'LoginCancelled'
    Same $c $absent 'cancel with original resources absent'
    Check (-not (Test-AiPending $c)) 'absent rollback completes'
    Set-FixtureLogin $c $one -Child
    $a=Invoke-AiOperation $c 'Add'
    Check ((Get-AiRecords $c).Count -eq 1) 'login from signed out'
    $bad=New-AiJournal $c 'Activate' (Get-AiNativeState $c)
    $bad.Phase='NativeVerified'
    Fails {Restore-AiTransaction $c $bad} 'InvalidJournal'
    Remove-AiJournal $c
    # Unknown/current malformed auth and access-token-only states are never accepted.
    $native=Get-AiNativeState $c
    [IO.File]::WriteAllText($c.Resources[0].Path,'malformed')
    Fails {Invoke-AiOperation $c 'Save'} 'InvalidData'
    [IO.File]::WriteAllBytes($c.Resources[0].Path,[Convert]::FromBase64String($native.credential.Data))
    $v=ConvertFrom-AiJson ([IO.File]::ReadAllText($c.Resources[0].Path));$v.Remove('refresh')
    [IO.File]::WriteAllText($c.Resources[0].Path,($v|ConvertTo-Json -Depth 20 -Compress))
    Fails {Invoke-AiOperation $c 'Save'} 'IdentityUnverified'
    [IO.File]::WriteAllBytes($c.Resources[0].Path,[Convert]::FromBase64String($native.credential.Data))
    # Store/backend binding is not inferred from file names.
    $backend=$c.Backend;$c.Backend='synthetic-incompatible'
    Fails {Invoke-AiOperation $c 'Save'} 'ProtectedReadFailed'
    $c.Backend=$backend
    # Lock is held across independent PowerShell processes and all homes of this provider.
    $worker=Start-FixtureWorker $c 'Lock'
    try { Fails {Invoke-AiOperation $c 'Save'} 'ProviderLocked' }
    finally {
        $release=Join-Path ([IO.Path]::GetDirectoryName($c.Home)) 'release.signal'
        & $c.PathBoundary $release;[IO.File]::WriteAllText($release,'release')
        $worker.WaitForExit();$worker.Dispose()
    }
    foreach($point in @('Prepared','Wrote-credential','NativeVerified','Promoted','Completed')) {
        $c=New-FixtureContext (Join-Path $Root ('interrupt-'+$provider+'-'+$point)) $provider
        $one=New-FixtureSnapshot $c 'one' $marker
        $two=New-FixtureSnapshot $c 'two' ($marker+'two')
        Set-FixtureNative $c $one;$a=Invoke-AiOperation $c 'Save'
        Set-FixtureNative $c $two;$b=Invoke-AiOperation $c 'Save'
        Invoke-AiOperation $c 'Activate' $a.Id | Out-Null
        $before=Get-AiNativeState $c
        $worker=Start-FixtureWorker $c 'Interrupt' $point $b.Id
        try { $worker.Kill();$worker.WaitForExit() } finally {$worker.Dispose()}
        Check (Test-AiPending $c) ('abrupt loss retains journal '+$point)
        Fails {Invoke-AiOperation $c 'Save'} 'RecoveryRequired'
        $j=Read-AiProtected $c 'pending.journal'
        Assert-AiPrivateAcl $c (Get-AiProtectedPath $c 'pending.journal')
        Check (-not [IO.File]::ReadAllText((Get-AiProtectedPath $c 'pending.journal')).Contains($marker)) 'journal DPAPI protected'
        $lock=Enter-AiLock $c
        try { $result=Restore-AiTransaction $c $j } finally {Exit-AiLock $lock}
        Check (-not (Test-AiPending $c)) ('explicit recovery completes '+$point)
        if($point -in @('Prepared','Wrote-credential')) {
            Check ($result -eq 'Restored') 'unverified rolls back'
            Same $c $before 'interrupted rollback exact'
        } else {
            Check ((Get-AiIdentity $c (Get-AiNativeState $c)).User -ceq 'two') 'verified activation rolls forward'
            Check ((Get-AiRecords $c).Count -eq 2) 'idempotent promotion no duplicate'
        }
    }
    # Original absence plus an abrupt stop after only one native resource was written.
    $c=New-FixtureContext (Join-Path $Root ('partial-absence-'+$provider)) $provider
    Set-FixtureNative $c (New-FixtureSnapshot $c 'one' $marker);$a=Invoke-AiOperation $c 'Save'
    foreach($r in $c.Resources){Assert-AiPath $c $r.Path;[IO.File]::Delete($r.Path)}
    $absent=Get-AiNativeState $c
    $worker=Start-FixtureWorker $c 'Interrupt' 'Wrote-credential' $a.Id
    try{$worker.Kill();$worker.WaitForExit()}finally{$worker.Dispose()}
    $lock=Enter-AiLock $c
    try{Restore-AiTransaction $c (Read-AiProtected $c 'pending.journal')|Out-Null}finally{Exit-AiLock $lock}
    Same $c $absent 'partial interrupted rollback does not recreate originally absent files'
    # External edits defeat automatic rollback, even if only a sibling value in shared JSON changed.
    $c=New-FixtureContext (Join-Path $Root ('conflict-'+$provider)) $provider
    Set-FixtureNative $c (New-FixtureSnapshot $c 'one' $marker);$a=Invoke-AiOperation $c 'Save'
    Set-FixtureNative $c (New-FixtureSnapshot $c 'two' ($marker+'two'));$b=Invoke-AiOperation $c 'Save'
    Invoke-AiOperation $c 'Activate' $a.Id | Out-Null
    $worker=Start-FixtureWorker $c 'Interrupt' 'Wrote-credential' $b.Id
    try {$worker.Kill();$worker.WaitForExit()} finally {$worker.Dispose()}
    $j=Read-AiProtected $c 'pending.journal'
    $shared=ConvertFrom-AiJson ([IO.File]::ReadAllText($c.Resources[1].Path));$shared.externalEdit='keep'
    [IO.File]::WriteAllText($c.Resources[1].Path,($shared|ConvertTo-Json -Depth 20 -Compress))
    $external=Get-AiNativeState $c
    $journalBefore=Read-AiFile $c (Get-AiProtectedPath $c 'pending.journal')
    Fails {Restore-AiTransaction $c $j} 'ExternalConflict'
    Same $c $external 'external conflict preserves every resource'
    Check (Test-AiSameState $journalBefore (Read-AiFile $c (Get-AiProtectedPath $c 'pending.journal'))) 'external conflict preserves evidence'
    # Unknown and undecryptable journals block all further mutations without replacing evidence.
    $jp=Get-AiProtectedPath $c 'pending.journal'
    $good=[IO.File]::ReadAllBytes($jp)
    [IO.File]::WriteAllBytes($jp,[byte[]](3,2,1))
    Fails {Invoke-AiOperation $c 'Save'} 'RecoveryRequired'
    Fails {Read-AiProtected $c 'pending.journal'} 'ProtectedReadFailed'
    [IO.File]::WriteAllBytes($jp,$good)
    $j.Schema=99;Write-AiProtected $c 'pending.journal' $j
    Fails {Read-AiProtected $c 'pending.journal'} 'ProtectedReadFailed'
    [IO.File]::WriteAllBytes($jp,$good)
    $j=Read-AiProtected $c 'pending.journal';$j.Home+='-wrong'
    Fails {Restore-AiTransaction $c $j} 'InvalidJournal'
    # Evidence is deliberately retained until all refusal assertions above have passed.
    Check (Test-AiPending $c) 'unresolved conflicts remain pending'
}
