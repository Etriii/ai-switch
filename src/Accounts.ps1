function Assert-AiRecord($C, $Record, [string]$Id) {
    if ($Id -notmatch '^[a-f0-9]{32}$' -or $Record.Id -cne $Id -or $Record.Schema -ne 1 -or
        $Record.Provider -ne $C.Provider -or $Record.Backend -ne $C.Backend -or
        $Record.Revision -notmatch '^[a-f0-9]{32}$' -or $Record.OperationId -notmatch '^[a-f0-9]{32}$') { Stop-Ai 'InvalidRecord' }
    foreach ($key in @('User','Account','Workspace')) {
        if ($Record.Identity[$key] -isnot [string] -or [string]::IsNullOrWhiteSpace($Record.Identity[$key])) { Stop-Ai 'InvalidRecord' }
    }
    Assert-AiSnapshot $C $Record.Snapshot
}

function Get-AiRecords($C) {
    Assert-AiPath $C $C.Store
    if (-not [IO.Directory]::Exists($C.Store)) { return ,@() }
    Assert-AiPrivateAcl $C $C.Store
    $records = @()
    foreach ($path in [IO.Directory]::GetFileSystemEntries($C.Store)) {
        $name = [IO.Path]::GetFileName($path)
        if ([IO.Directory]::Exists($path)) { Stop-Ai 'UnknownStoreEntry' }
        if ($name -in @('pending.journal','collector.owner')) { continue }
        if ($name -notmatch '^[a-f0-9]{32}\.record$') { Stop-Ai 'UnknownStoreEntry' }
        $record = Read-AiProtected $C $name
        Assert-AiRecord $C $record $name.Substring(0,32)
        foreach ($old in $records) { if (Test-AiIdentity $old.Identity $record.Identity) { Stop-Ai 'DuplicateStoreIdentity' } }
        $records += ,$record
    }
    return ,$records
}

function Find-AiRecord($Records, $Identity) {
    foreach ($record in $Records) { if (Test-AiIdentity $record.Identity $Identity) { return $record } }
    return $null
}

function New-AiPromotion($C, $Old, $Identity, $Snapshot, [string]$OperationId) {
    $id = [guid]::NewGuid().ToString('N'); $expected = ''
    if ($null -ne $Old) { $id=$Old.Id; $expected=$Old.Revision }
    $record = @{Schema=1;Provider=$C.Provider;Backend=$C.Backend;Id=$id;
        Revision=[guid]::NewGuid().ToString('N');OperationId=$OperationId;
        Identity=$Identity;Snapshot=$Snapshot;Updated=(& $C.Clock).ToString('o')}
    if ($null -ne $Old -and $Old.ContainsKey('Quota')) { $record.Quota=$Old.Quota }
    return @{Expected=$expected;Record=$record}
}

function Test-AiPending($C) {
    $path = Get-AiProtectedPath $C 'pending.journal'; Assert-AiPath $C $path
    if ([IO.Directory]::Exists($path)) { Stop-Ai 'InvalidJournal' }
    return [IO.File]::Exists($path)
}

function Invoke-AiOperation($C, [string]$Action, [string]$Id='', [bool]$Confirmed=$false,
    [bool]$ImportCurrent=$false, [bool]$DiscardUnmanaged=$false) {
    Assert-AiContext $C
    Assert-AiReady $C
    $lock = Enter-AiLock $C
    try {
        Assert-AiReady $C
        if (Test-AiPending $C) { Stop-Ai 'RecoveryRequired' }
        Initialize-AiStore $C
        $records = Get-AiRecords $C
        if ($Action -eq 'List') { return ,$records }
        if ($Action -notin @('Save','Add','Reauthenticate','Activate','Remove')) { Stop-Ai 'InvalidAction' }
        $selected = $null
        if ($Action -in @('Reauthenticate','Activate','Remove')) {
            if ($Id -notmatch '^[a-f0-9]{32}$') { Stop-Ai 'InvalidRecordId' }
            foreach ($record in $records) { if ($record.Id -eq $Id) { $selected=$record } }
            if ($null -eq $selected) { Stop-Ai 'RecordMissing' }
        }
        $before = Get-AiNativeState $C
        $identity = Get-AiIdentity $C $before
        $current = Find-AiRecord $records $identity
        if ($Action -eq 'Remove') {
            if (-not $Confirmed) { Stop-Ai 'ConfirmationRequired' }
            if (Test-AiIdentity $selected.Identity $identity) { Assert-AiReady $C -Processes }
            Assert-AiNativeState $C $before
            # No pending transaction may coexist with deletion. Future writes require the old revision.
            $path = Get-AiProtectedPath $C ($Id + '.record'); Assert-AiPath $C $path
            [IO.File]::Delete($path)
            return @{Status='Removed';Id=$Id}
        }
        if ($Action -eq 'Activate' -and (Test-AiIdentity $selected.Identity $identity)) {
            Assert-AiNativeState $C $before
            return @{Status='AlreadyActive';Id=$Id}
        }
        $desired=$null
        if ($Action -eq 'Activate') {
            $desired=Get-AiDesiredState $C $selected.Snapshot $before
            if (-not (Test-AiIdentity (Get-AiIdentity $C $desired) $selected.Identity)) { Stop-Ai 'IdentityMismatch' }
        }
        Assert-AiReady $C -Processes
        if ($Action -eq 'Save') {
            if ($null -eq $identity) { Stop-Ai 'SignedOut' }
            Assert-AiNativeState $C $before
            $p = New-AiPromotion $C $current $identity (Get-AiSnapshot $C $before) ([guid]::NewGuid().ToString('N'))
            Write-AiProtected $C ($p.Record.Id + '.record') $p.Record
            return @{Status='Saved';Id=$p.Record.Id}
        }
        if ($null -ne $identity -and $null -eq $current -and -not $ImportCurrent -and -not $DiscardUnmanaged) { Stop-Ai 'UnmanagedImportRequired' }
        if ($DiscardUnmanaged -and -not $Confirmed) { Stop-Ai 'UnmanagedWarningRequired' }
        # Persist provider-owned refresh rotations under the observed identity before leaving it.
        if ($null -ne $identity -and ($null -ne $current -or $ImportCurrent)) {
            $p = New-AiPromotion $C $current $identity (Get-AiSnapshot $C $before) ([guid]::NewGuid().ToString('N'))
            Assert-AiNativeState $C $before
            Write-AiProtected $C ($p.Record.Id + '.record') $p.Record
            $records = Get-AiRecords $C
            if ($null -ne $selected) { $selected = Find-AiRecord $records $selected.Identity }
        }
        Assert-AiReady $C -Processes
        Assert-AiNativeState $C $before
        $j = New-AiJournal $C $Action $before
        try {
            if ($Action -eq 'Activate') {
                Set-AiNativePlan $C $j $desired
            } else {
                # A provider adapter must journal its exact owned writes. Unknown native login effects stay gated.
                $exitCode = & $C.Login $C $j
                if ($exitCode -eq 130) { Stop-Ai 'LoginCancelled' }
                if ($exitCode -ne 0) { Stop-Ai 'LoginFailed' }
            }
            Assert-AiReady $C -Processes
            $after = Get-AiNativeState $C
            Assert-AiNativeState $C $j.After
            $newIdentity = Get-AiIdentity $C $after
            if ($null -eq $newIdentity) { Stop-Ai 'IdentityUnverified' }
            if ($null -ne $selected -and -not (Test-AiIdentity $selected.Identity $newIdentity)) { Stop-Ai 'IdentityMismatch' }
            $old = Find-AiRecord $records $newIdentity
            $p = New-AiPromotion $C $old $newIdentity (Get-AiSnapshot $C $after) $j.Id
            $j.Identity=$newIdentity; $j.After=$after; $j.Promotions=@($p); $j.Phase='NativeVerified'
            Write-AiProtected $C 'pending.journal' $j
            & $C.Checkpoint 'NativeVerified'
            Complete-AiPromotions $C $j
            return @{Status='Activated';Id=$p.Record.Id}
        } catch {
            $code = Get-AiSafeError $_.Exception.Message
            # Only an unverified activation rolls back. Promotion failures retain evidence for roll-forward.
            if ($j.Phase -in @('Prepared','Writing')) {
                try { Restore-AiTransaction $C $j | Out-Null } catch { Stop-Ai 'RecoveryRequired' }
            }
            Stop-Ai $code
        }
    } finally { Exit-AiLock $lock }
}

function Invoke-AiAccountOperation {
    param([ValidateSet('codex','claude')][string]$Provider,
        [ValidateSet('Save','Add','Reauthenticate','Activate','Remove')][string]$Action,
        [string]$Id='', [switch]$Confirm, [switch]$ImportCurrent, [switch]$DiscardUnmanaged)
    try {
        $c=New-AiNativeContext $Provider
        Assert-AiReady $c
        Invoke-AiOperation $c $Action $Id $Confirm.IsPresent $ImportCurrent.IsPresent $DiscardUnmanaged.IsPresent
    }
    catch { throw [InvalidOperationException]::new((Get-AiSafeError $_.Exception.Message)) }
}

function Get-AiSavedAccount {
    param([ValidateSet('codex','claude')][string]$Provider)
    try {
        $c = New-AiNativeContext $Provider
        Assert-AiReady $c
        # Public output never includes decrypted snapshots, revisions or provider credentials.
        foreach ($r in (Invoke-AiOperation $c 'List')) { [pscustomobject]@{Id=$r.Id;Identity=$r.Identity} }
    } catch { throw [InvalidOperationException]::new((Get-AiSafeError $_.Exception.Message)) }
}

function Get-AiPendingRecovery {
    param([ValidateSet('codex','claude')][string]$Provider)
    $c = New-AiNativeContext $Provider
    [pscustomobject]@{Provider=$Provider;Pending=(Test-AiPending $c);NativeSupported=$false}
}

function Restore-AiPendingOperation {
    param([ValidateSet('codex','claude')][string]$Provider,[switch]$Confirm)
    if (-not $Confirm) { Stop-Ai 'ConfirmationRequired' }
    $c = New-AiNativeContext $Provider
    Assert-AiReady $c
    $lock = Enter-AiLock $c
    try { Restore-AiTransaction $c (Read-AiProtected $c 'pending.journal') }
    catch { throw [InvalidOperationException]::new((Get-AiSafeError $_.Exception.Message)) }
    finally { Exit-AiLock $lock }
}
