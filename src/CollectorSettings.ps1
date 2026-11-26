function Get-AiCollectorCommand {
    return 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "'+(Join-Path $PSScriptRoot 'claude-collector.ps1')+'"'
}

function Get-AiCollectorPreview($C) {
    return @(('User setting: '+(Join-Path $C.Home 'settings.json')+' -> statusLine'),
        ('Owned receipt: '+(Join-Path $C.Store 'collector.owner')),
        ('Runtime callback: '+(Join-Path $PSScriptRoot 'claude-collector.ps1')),
        ('Proposed statusLine value: '+(@{type='command';command=(Get-AiCollectorCommand)}|ConvertTo-Json -Compress)),
        'Disable removes only the unchanged installed key; edits are preserved. Enable requires verified provenance; existing commands/overrides refuse enablement.')
}

function Get-AiCollectorOwnership($C) {
    $receiptPath=Get-AiProtectedPath $C 'collector.owner'
    if(-not [IO.File]::Exists($receiptPath)){return 'Absent'}
    try {
        $receipt=Read-AiProtected $C 'collector.owner'
        Assert-AiPath $C $receipt.Settings
        $state=Read-AiFile $C $receipt.Settings
        if(-not $state.Exists){return 'Conflict'}
        $map=ConvertFrom-AiJson ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($state.Data)))
        if($map -isnot [hashtable] -or -not $map.ContainsKey('statusLine')){return 'Conflict'}
        $key=$map.statusLine
        if($key -isnot [hashtable] -or $key.Count -ne 2 -or $key.type -cne 'command' -or
           $key.command -cne $receipt.Installed.command){return 'Conflict'}
        return 'Owned'
    } catch {return 'Conflict'}
}

function Set-AiCollectorSetting($C,[string]$Settings,[string]$Command,[bool]$Enable) {
    # Only an established adapter may supply this capability. Native context refuses B03/B04.
    & $C.CollectionCapability
    Assert-AiPath $C $Settings
    $lock=Enter-AiLock $C
    try {
        if(Test-AiPending $C){Stop-Ai 'RecoveryRequired'}
        $before=Read-AiFile $C $Settings
        $map=@{}
        if($before.Exists){$map=ConvertFrom-AiJson ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($before.Data)))}
        if($map -isnot [hashtable]){Stop-Ai 'CollectorSettingsInvalid'}
        $receiptPath=Get-AiProtectedPath $C 'collector.owner'
        if($Enable) {
            if($map.ContainsKey('statusLine')){Stop-Ai 'CollectorExistingCommand'}
            if([IO.File]::Exists($receiptPath)){Stop-Ai 'CollectorOwnershipConflict'}
            Initialize-AiStore $C
            $installed=@{type='command';command=$Command}
            $receipt=@{Schema=1;Provider=$C.Provider;Backend=$C.Backend;Settings=$Settings;
                PreviousPresent=$false;Installed=$installed;Phase='Prepared'}
            Write-AiProtected $C 'collector.owner' $receipt
            $map.statusLine=$installed
        } else {
            if(-not [IO.File]::Exists($receiptPath)){Stop-Ai 'CollectorNotOwned'}
            $receipt=Read-AiProtected $C 'collector.owner'
            if($receipt.Settings -cne $Settings){Stop-Ai 'CollectorOwnershipConflict'}
            if(-not $map.ContainsKey('statusLine')) {
                # Absent key already restored, including an interrupted disable.
                [IO.File]::Delete($receiptPath);return
            }
            $key=$map.statusLine
            if($key -isnot [hashtable] -or $key.Count -ne 2 -or $key.type -cne 'command' -or
               $key.command -cne $receipt.Installed.command){Stop-Ai 'CollectorOwnershipConflict'}
            $map.Remove('statusLine')
        }
        $state=@{Exists=$true;Data=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($map|ConvertTo-Json -Depth 100)));Acl=$before.Acl}
        # Content + ACL are rechecked before replacement and again after injected concurrency boundary.
        Write-AiFile $C $Settings $state $before
        if($Enable){$receipt.Phase='Installed';Write-AiProtected $C 'collector.owner' $receipt}
        else {[IO.File]::Delete($receiptPath)}
    } finally {Exit-AiLock $lock}
}
