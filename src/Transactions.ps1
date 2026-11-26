function Assert-AiContext($C) {
    foreach ($key in @('Provider','Backend','Home','Store','Resources','PathBoundary','Capability','Processes','Observe','Login','Clock','BeforeWrite','Checkpoint','Protect','Unprotect')) {
        if (-not $C.ContainsKey($key) -or $null -eq $C[$key]) { Stop-Ai 'IncompleteBoundary' }
    }
    if ($C.Provider -notin @('codex','claude')) { Stop-Ai 'UnsupportedProvider' }
    $ids = @{}
    foreach ($r in $C.Resources) {
        if ($r.Id -notmatch '^[a-z-]{1,40}$' -or $ids.ContainsKey($r.Id) -or $r.Kind -notin @('File','JsonFields')) { Stop-Ai 'InvalidResource' }
        if (-not [IO.Path]::IsPathRooted($r.Path) -or $r.Path -ne [IO.Path]::GetFullPath($r.Path)) { Stop-Ai 'InvalidResource' }
        if ($r.Kind -eq 'JsonFields' -and $r.Fields.Count -eq 0) { Stop-Ai 'InvalidResource' }
        $ids[$r.Id] = $true
        Assert-AiPath $C $r.Path
    }
    if ($C.Resources.Count -eq 0) { Stop-Ai 'UnsupportedBackend' }
}

function Assert-AiReady($C, [switch]$Processes) {
    & $C.Capability
    if ($Processes -and (& $C.Processes)) { Stop-Ai 'ProviderBusy' }
}

function Get-AiNativeState($C) {
    $states = @{}
    foreach ($r in $C.Resources) { $states[$r.Id] = Read-AiFile $C $r.Path }
    return $states
}

function Assert-AiNativeState($C, $Expected) {
    $current = Get-AiNativeState $C
    foreach ($r in $C.Resources) {
        if (-not (Test-AiSameState $current[$r.Id] $Expected[$r.Id])) { Stop-Ai 'ExternalConflict' }
    }
}

function Get-AiSnapshot($C, $States) {
    $snapshot = @{}
    foreach ($r in $C.Resources) {
        $state = $States[$r.Id]
        if ($r.Kind -eq 'File') { $snapshot[$r.Id] = @{Exists=$state.Exists;Data=$state.Data} }
        else {
            $map = @{}
            if ($state.Exists) { $map = ConvertFrom-AiJson ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($state.Data))) }
            if ($map -isnot [hashtable]) { Stop-Ai 'InvalidResource' }
            $fields = @{}
            foreach ($field in $r.Fields) { $fields[$field] = @{Exists=$map.ContainsKey($field);Value=$map[$field]} }
            $snapshot[$r.Id] = @{Fields=$fields}
        }
    }
    return $snapshot
}

function Assert-AiSnapshot($C, $Snapshot) {
    if ($Snapshot -isnot [hashtable] -or $Snapshot.Count -ne $C.Resources.Count) { Stop-Ai 'InvalidSnapshot' }
    foreach ($r in $C.Resources) {
        if (-not $Snapshot.ContainsKey($r.Id)) { Stop-Ai 'InvalidSnapshot' }
        $part = $Snapshot[$r.Id]
        if ($r.Kind -eq 'File') {
            if ($part.Exists -isnot [bool] -or $part.Data -isnot [string]) { Stop-Ai 'InvalidSnapshot' }
            if (-not $part.Exists -and $part.Data -ne '') { Stop-Ai 'InvalidSnapshot' }
            try { [Convert]::FromBase64String($part.Data) | Out-Null } catch { Stop-Ai 'InvalidSnapshot' }
        } else {
            if ($part.Fields.Count -ne $r.Fields.Count) { Stop-Ai 'InvalidSnapshot' }
            foreach ($f in $r.Fields) {
                if (-not $part.Fields.ContainsKey($f) -or $part.Fields[$f].Exists -isnot [bool]) { Stop-Ai 'InvalidSnapshot' }
            }
        }
    }
}

function Get-AiDesiredState($C, $Snapshot, $Before) {
    Assert-AiSnapshot $C $Snapshot
    $after = @{}
    foreach ($r in $C.Resources) {
        $part = $Snapshot[$r.Id]; $old = $Before[$r.Id]
        if ($r.Kind -eq 'File') {
            $data = $part.Data; $exists = $part.Exists
        } else {
            $map = @{}
            if ($old.Exists) { $map = ConvertFrom-AiJson ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($old.Data))) }
            if ($map -isnot [hashtable]) { Stop-Ai 'InvalidResource' }
            foreach ($field in $r.Fields) {
                if ($part.Fields[$field].Exists) { $map[$field] = $part.Fields[$field].Value }
                else { $map.Remove($field) }
            }
            $exists = $old.Exists -or $map.Count -gt 0
            $data = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($map | ConvertTo-Json -Depth 90 -Compress)))
        }
        $acl = $old.Acl
        if ($exists -and -not $old.Exists) {
            $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
            $a = New-Object Security.AccessControl.FileSecurity
            $a.SetOwner($sid); $a.SetGroup($sid); $a.SetAccessRuleProtection($true,$false)
            foreach ($who in @($sid,[Security.Principal.SecurityIdentifier]::new('S-1-5-18'))) {
                $a.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($who,'FullControl','Allow'))
            }
            $acl = Get-AiAclText $a
        }
        $hash = 'absent'
        if ($exists) { $hash = Get-AiHash ([Convert]::FromBase64String($data)) }
        else { $data=''; $acl='' }
        $after[$r.Id] = @{Exists=$exists;Data=$data;Hash=$hash;Acl=$acl}
    }
    return $after
}

function Get-AiIdentity($C, $State) {
    $identity = & $C.Observe $State
    if ($null -eq $identity) { return $null }
    # Identity is adapter-verified, never inferred from email, labels or an active pointer.
    foreach ($field in @('User','Account','Workspace')) {
        if (-not $identity.ContainsKey($field) -or $identity[$field] -isnot [string] -or
            [string]::IsNullOrWhiteSpace($identity[$field]) -or $identity[$field].Length -gt 512) { Stop-Ai 'IdentityUnverified' }
    }
    return $identity
}

function Test-AiIdentity($A, $B) {
    if ($null -eq $A -or $null -eq $B) { return $null -eq $A -and $null -eq $B }
    return $A.User -ceq $B.User -and $A.Account -ceq $B.Account -and $A.Workspace -ceq $B.Workspace
}

function New-AiJournal($C, [string]$Operation, $Before) {
    $paths = @{}; foreach ($r in $C.Resources) { $paths[$r.Id] = $r.Path }
    $j = @{Schema=1;Provider=$C.Provider;Backend=$C.Backend;Home=$C.Home;Paths=$paths;
        Id=[guid]::NewGuid().ToString('N');Operation=$Operation;Phase='Prepared';Before=$Before;
        After=$Before;Promotions=@();Identity=$null;Time=(& $C.Clock).ToString('o')}
    Write-AiProtected $C 'pending.journal' $j
    & $C.Checkpoint 'Prepared'
    return $j
}

function Set-AiNativePlan($C, $J, $After) {
    $J.After = $After; $J.Phase = 'Writing'
    Write-AiProtected $C 'pending.journal' $J
    & $C.Checkpoint 'Writing'
    Assert-AiReady $C -Processes
    Assert-AiNativeState $C $J.Before
    $expected=@{}; foreach ($r in $C.Resources) { $expected[$r.Id]=$J.Before[$r.Id] }
    foreach ($r in $C.Resources) {
        Assert-AiReady $C -Processes
        Assert-AiNativeState $C $expected
        Write-AiFile $C $r.Path $After[$r.Id] $J.Before[$r.Id]
        $expected[$r.Id]=$After[$r.Id]
        & $C.Checkpoint ('Wrote-' + $r.Id)
    }
}

function Assert-AiJournal($C, $J) {
    if ($J.Home -ne $C.Home -or $J.Id -notmatch '^[a-f0-9]{32}$' -or
        $J.Phase -notin @('Prepared','Writing','NativeVerified','Promoting','Completed') -or
        $J.Paths.Count -ne $C.Resources.Count -or $J.Before.Count -ne $C.Resources.Count -or $J.After.Count -ne $C.Resources.Count) { Stop-Ai 'InvalidJournal' }
    foreach ($r in $C.Resources) {
        if ($J.Paths[$r.Id] -ne $r.Path) { Stop-Ai 'JournalBindingMismatch' }
        foreach ($state in @($J.Before[$r.Id],$J.After[$r.Id])) {
            if ($state.Exists -isnot [bool] -or $state.Hash -isnot [string] -or $state.Acl -isnot [string]) { Stop-Ai 'InvalidJournal' }
            try { $bytes = [Convert]::FromBase64String($state.Data) } catch { Stop-Ai 'InvalidJournal' }
            if ($state.Exists -and (Get-AiHash $bytes) -ne $state.Hash) { Stop-Ai 'InvalidJournal' }
            if (-not $state.Exists -and ($state.Hash -ne 'absent' -or $state.Data -ne '' -or $state.Acl -ne '')) { Stop-Ai 'InvalidJournal' }
        }
    }
    foreach ($p in $J.Promotions) { Assert-AiRecord $C $p.Record $p.Record.Id }
    if ($J.Phase -in @('NativeVerified','Promoting','Completed')) {
        if ($J.Promotions.Count -ne 1 -or $null -eq $J.Identity) { Stop-Ai 'InvalidJournal' }
        if (-not (Test-AiIdentity $J.Identity $J.Promotions[0].Record.Identity)) { Stop-Ai 'InvalidJournal' }
    }
}

function Complete-AiPromotions($C, $J) {
    $J.Phase = 'Promoting'; Write-AiProtected $C 'pending.journal' $J
    & $C.Checkpoint 'Promoting'
    foreach ($p in $J.Promotions) {
        $path = Get-AiProtectedPath $C ($p.Record.Id + '.record')
        if ([IO.File]::Exists($path)) {
            $current = Read-AiProtected $C ($p.Record.Id + '.record')
            Assert-AiRecord $C $current $p.Record.Id
            if ($current.OperationId -eq $J.Id) { continue }
            if ($p.Expected -eq '' -or $current.Revision -ne $p.Expected) { Stop-Ai 'RecordConflict' }
        } elseif ($p.Expected -ne '') { Stop-Ai 'RecordConflict' }
        Write-AiProtected $C ($p.Record.Id + '.record') $p.Record
        & $C.Checkpoint 'Promoted'
    }
    $J.Phase = 'Completed'; Write-AiProtected $C 'pending.journal' $J
    & $C.Checkpoint 'Completed'
    Remove-AiJournal $C
}

function Remove-AiJournal($C) {
    $journal=Read-AiProtected $C 'pending.journal'
    if($journal.ContainsKey('LoginHome')){Remove-AiCodexLoginHome $C $journal}
    $path = Get-AiProtectedPath $C 'pending.journal'; Assert-AiPath $C $path
    [IO.File]::Delete($path)
}

function Restore-AiTransaction($C, $J) {
    Assert-AiJournal $C $J
    Assert-AiReady $C -Processes
    if($J.Operation -eq 'Usage' -and $J.Phase -in @('Prepared','Writing') -and $J.ContainsKey('LoginHome')) {
        if($J.ContainsKey('QueryStarted') -and $J.QueryStarted -eq $false) {
            Assert-AiNativeState $C $J.Before
            Remove-AiJournal $C
            return 'Restored'
        }
        Complete-AiCodexUsage $C $J
        return 'Promoted'
    }
    if ($J.Phase -eq 'Completed') { Remove-AiJournal $C; return 'Cleaned' }
    if ($J.Phase -in @('NativeVerified','Promoting')) {
        Assert-AiNativeState $C $J.After
        $verified=Get-AiNativeState $C
        if($J.Operation -eq 'Usage') {
            $verified=Get-AiDesiredState $C $J.Promotions[0].Record.Snapshot $verified
        }
        if (-not (Test-AiIdentity (Get-AiIdentity $C $verified) $J.Identity)) { Stop-Ai 'IdentityMismatch' }
        Complete-AiPromotions $C $J
        return 'Promoted'
    }
    # Validate every resource before restoring any. A conflict preserves the entire journal.
    $current = Get-AiNativeState $C
    foreach ($r in $C.Resources) {
        if (-not (Test-AiSameState $current[$r.Id] $J.Before[$r.Id]) -and
            -not (Test-AiSameState $current[$r.Id] $J.After[$r.Id])) { Stop-Ai 'ExternalConflict' }
    }
    foreach ($r in $C.Resources) {
        Assert-AiReady $C -Processes
        Write-AiFile $C $r.Path $J.Before[$r.Id] $current[$r.Id]
    }
    Remove-AiJournal $C
    return 'Restored'
}
