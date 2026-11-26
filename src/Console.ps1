function ConvertTo-AiDisplay($Value) {
    if($null -eq $Value){return ''}
    # Block terminal escapes, controls and bidi formatting in provider labels and paths.
    return [regex]::Replace([string]$Value,'[\p{Cc}\p{Cf}]','?')
}

function Get-AiProviderView($C) {
    if($C.ContainsKey('Deferred') -and $C.Deferred) {
        return @{Header=@('Claude support is deferred from this release.',
            'Use the official claude command and native /usage.',
            'Account switching and usage collection are unavailable.');
            Items=@(@{Kind='Back';Label='Back';Detail=''});Native='Unknown';Reason='NativeClaudeUnverified'}
    }
    $reason='';$records=@();$identity=$null;$native='Unknown';$pending=$false
    try {$pending=Test-AiPending $C} catch {$reason=Get-AiSafeError $_.Exception.Message}
    try {
        Assert-AiReady $C
        $records=Get-AiRecords $C
        $identity=Get-AiIdentity $C (Get-AiNativeState $C)
        if($null -eq $identity){$native='Signed out'}
        elseif($null -ne (Find-AiRecord $records $identity)) {
            $activeRecord=Find-AiRecord $records $identity
            $native='Saved: '+(ConvertTo-AiDisplay $identity.Display)+' ['+$activeRecord.Id.Substring(0,8)+']'
        }
        else {$native='Unmanaged: '+(ConvertTo-AiDisplay $identity.Display)}
    } catch {$reason=Get-AiSafeError $_.Exception.Message}
    $header=@(($C.Provider+' | Native identity: '+$native),('Home: '+(ConvertTo-AiDisplay $C.Home)),
        'This terminal environment only; other terminals may use different homes/accounts.')
    if(-not $C.Available){$header+='Provider executable missing.'}
    if($reason){$header+=('Capability blocked: '+$reason+'; saved records/identity may be unavailable.')}
    if($pending){$header+='Pending recovery: credential actions blocked until explicitly resolved.'}
    $items=@()
    foreach($r in ($records|Sort-Object {$_.Id})) {
        $active=Test-AiIdentity $identity $r.Identity
        $label=ConvertTo-AiDisplay $r.Identity.Display
        $prefix='  ';if($active){$prefix='* '}
        $q=$null;if($r.ContainsKey('Quota')){$q=$r.Quota}
        $items+=@{Kind='Account';Id=$r.Id;Label=($prefix+$label+' ['+$r.Id.Substring(0,8)+']');
            Detail=(Format-AiQuota $q (& $C.Clock));Record=$r}
    }
    if($items.Count -eq 0 -and -not $reason){$header+='No saved accounts.'}
    if($pending){$items+=@{Kind='Recover';Label='Review pending recovery';Detail='Explicit confirmation required; unsupported adapters still refuse.'}}
    if($native.StartsWith('Unmanaged')){$items+=@{Kind='Save';Label='Save current login';Detail='Import the verified native identity before switching away.'}}
    foreach($a in @('Add','Remove','Refresh')) {
        $labels=@{Add='Add account';Remove='Remove saved account';Refresh='Refresh usage'}
        $items+=@{Kind=$a;Label=$labels[$a];Detail=''}
    }
    if($C.Provider -eq 'claude') {
        $ownership=Get-AiCollectorOwnership $C
        $kind='Enable';if($ownership -ne 'Absent'){$kind='Disable'}
        if($ownership -eq 'Conflict'){$header+='Collector ownership conflict: current settings will be preserved.'}
        $items+=@{Kind=$kind;Label=($kind+' usage collection');Detail='B03: session/account/home provenance unverified.'}
    }
    $items+=@{Kind='Back';Label='Back';Detail=''}
    return @{Header=$header;Items=$items;Native=$native;Reason=$reason}
}

function New-AiConsoleIO {
    $original=@{Cursor=[Console]::CursorVisible;Control=[Console]::TreatControlCAsInput;Color=[Console]::ForegroundColor}
    return @{
        Begin={ [Console]::TreatControlCAsInput=$true;[Console]::CursorVisible=$false };
        End={ [Console]::CursorVisible=$original.Cursor;[Console]::TreatControlCAsInput=$original.Control;[Console]::ForegroundColor=$original.Color }.GetNewClosure();
        Read={
            $k=[Console]::ReadKey($true)
            if(($k.Modifiers -band [ConsoleModifiers]::Control) -and $k.Key -eq 'C'){return 'Cancel'}
            switch($k.Key){UpArrow{'Up'} DownArrow{'Down'} Enter{'Enter'} Escape{'Esc'} R{'Refresh'} default{'Ignore'}}
        };
        Size={ @{Width=[Math]::Max(20,[Console]::WindowWidth);Height=[Math]::Max(8,[Console]::WindowHeight)} };
        Draw={param($Lines)
            [Console]::Clear()
            foreach($line in $Lines){[Console]::WriteLine($line)}
        }
    }
}

function Get-AiMenuFrame($Header,$Items,[int]$Index,[int]$Width,[int]$Height) {
    # Reserve the last terminal row: WriteLine must not scroll the whole frame.
    $lines=@();$width=[Math]::Max(10,$Width-1)
    foreach($h in $Header) {
        $safe=ConvertTo-AiDisplay $h
        for($p=0;$p -lt $safe.Length;$p+=$width){$lines+=$safe.Substring($p,[Math]::Min($width,$safe.Length-$p))}
    }
    if($Items[$Index].Detail) {
        foreach($detail in ($Items[$Index].Detail -split ' \| ')) {
            $safe=ConvertTo-AiDisplay $detail
            for($p=0;$p -lt $safe.Length;$p+=$width){$lines+=$safe.Substring($p,[Math]::Min($width,$safe.Length-$p))}
        }
    }
    $limit=[Math]::Max(1,$Height-7)
    if($lines.Count -gt $limit){$lines=@($lines|Select-Object -First ($limit-1));$lines+='More quota details: R (cache retained if refresh unsafe).'}
    $space=[Math]::Max(1,$Height-$lines.Count-3)
    $start=[Math]::Max(0,$Index-[int]($space/2));$start=[Math]::Min($start,[Math]::Max(0,$Items.Count-$space))
    $lines+=('Accounts/actions '+($start+1)+'-'+[Math]::Min($Items.Count,$start+$space)+' / '+$Items.Count)
    for($i=$start;$i -lt [Math]::Min($Items.Count,$start+$space);$i++) {
        $prefix='  ';if($i -eq $Index){$prefix='> '}
        $s=$prefix+(ConvertTo-AiDisplay $Items[$i].Label)
        $lines+=$s.Substring(0,[Math]::Min($width,$s.Length))
    }
    $lines+='Up/Down Enter Esc | R usage | Ctrl+C cancel'
    $frame=@()
    foreach($line in $lines){$frame+=$line.Substring(0,[Math]::Min($width,$line.Length))}
    return ,$frame
}

function Read-AiMenu($IO,$Header,$Items,[int]$Index=0,[bool]$Refresh=$false) {
    if($Items.Count -eq 0){return @{Kind='Back'}}
    $Index=[Math]::Min($Index,$Items.Count-1)
    while($true) {
        $size=& $IO.Size
        & $IO.Draw (Get-AiMenuFrame $Header $Items $Index $size.Width $size.Height)
        switch((& $IO.Read)) {
            'Cancel'{Stop-Ai 'UserCancelled'}
            'Esc'{return @{Kind='Back'}}
            'Up'{$Index=[Math]::Max(0,$Index-1)}
            'Down'{$Index=[Math]::Min($Items.Count-1,$Index+1)}
            'Enter'{return @{Kind='Select';Item=$Items[$Index];Index=$Index}}
            'Refresh'{if($Refresh){return @{Kind='Refresh';Item=$Items[$Index];Index=$Index}}}
        }
    }
}

function Show-AiMessage($IO,$Lines) {
    # Long quota/reset/error and preview messages scroll independently without data loss.
    $rows=@()
    $size=& $IO.Size;$width=[Math]::Max(10,$size.Width-4)
    foreach($line in $Lines) {
        $safe=ConvertTo-AiDisplay $line
        for($p=0;$p -lt $safe.Length;$p+=$width){$rows+=@{Kind='Line';Label=$safe.Substring($p,[Math]::Min($width,$safe.Length-$p));Detail=''}}
    }
    $null=Read-AiMenu $IO @('Details (Up/Down scroll; Enter/Esc returns)') $rows
}

function Confirm-AiMenu($IO,$Lines) {
    $r=Read-AiMenu $IO $Lines @(@{Kind='No';Label='Cancel';Detail=''},@{Kind='Yes';Label='Confirm';Detail=''})
    return $r.Kind -eq 'Select' -and $r.Item.Kind -eq 'Yes'
}

function Select-AiAccount($IO,$C,[string]$Title) {
    $view=Get-AiProviderView $C
    $accounts=@($view.Items|Where-Object {$_.Kind -eq 'Account'})
    if($accounts.Count -eq 0){Show-AiMessage $IO @('No available saved accounts.');return $null}
    $r=Read-AiMenu $IO @($Title) $accounts
    if($r.Kind -eq 'Select'){return $r.Item}
    return $null
}

function Invoke-AiPickerOperation($IO,$C,[string]$Action,[string]$Id='',[bool]$Confirmed=$false) {
    # Confirmation menus retain captured keys. Only the login callback inherits normal I/O.
    $operationContext=$C.Clone();$nativeLogin=$C.Login
    $operationContext.Login={param($Context,$Journal)
        & $IO.End
        try {return & $nativeLogin $Context $Journal} finally {& $IO.Begin}
    }.GetNewClosure()
    try {return Invoke-AiOperation $operationContext $Action $Id $Confirmed}
    catch {
        if($_.Exception.Message -eq 'UnmanagedImportRequired') {
            if(Confirm-AiMenu $IO @('Save the existing unmanaged login before replacement?')) {
                return Invoke-AiOperation $operationContext $Action $Id $false $true
            }
            if(Confirm-AiMenu $IO @('This unmanaged login has no saved switch-back copy. Continue without saving?')) {
                return Invoke-AiOperation $operationContext $Action $Id $true $false $true
            }
            return @{Status='Cancelled'}
        }
        if($_.Exception.Message -eq 'ReauthenticationRequired' -and $Id) {
            if(Confirm-AiMenu $IO @('Provider confirmed reauthentication required. Reauthenticate selected account?')) {
                return Invoke-AiOperation $operationContext 'Reauthenticate' $Id
            }
        }
        throw
    }
}

function Show-AiProvider($IO,$C) {
    $index=0
    while($true) {
        $view=Get-AiProviderView $C
        $r=Read-AiMenu $IO $view.Header $view.Items $index $true
        if($r.Kind -eq 'Back' -or $r.Item.Kind -eq 'Back'){return}
        $index=$r.Index;$item=$r.Item;$action=$item.Kind
        try {
            if($r.Kind -eq 'Refresh' -or $action -eq 'Refresh') {
                $account=$item
                if($item.Kind -ne 'Account'){$account=Select-AiAccount $IO $C 'Refresh usage for one account'}
                if($null -eq $account){continue}
                $message='Codex refresh unavailable for this backend. Cache retained.'
                if($C.Provider -eq 'codex' -and $C.Backend -eq 'codex-chatgpt-file-v1') {
                    $result=Invoke-AiCodexUsage $C $account.Id
                    $message='Usage refreshed. Active login preserved.'
                    if($result.Error){$message='Refresh failed: '+$result.Error+'. Previous observation retained.'}
                    $current=Get-AiProviderView $C
                    foreach($row in $current.Items){if($row.Kind -eq 'Account' -and $row.Id -eq $account.Id){$account=$row}}
                }
                if($C.Provider -eq 'claude'){$message='Claude: Cached / Last observed only. Use Claude normally or native /usage. B03 prevents accepting unattributed samples.'}
                Show-AiMessage $IO (@($message)+@($account.Detail -split ' \| '))
                continue
            }
            switch($action) {
                'Account' {
                    $null=Invoke-AiPickerOperation $IO $C 'Activate' $item.Id
                }
                'Save' {$null=Invoke-AiPickerOperation $IO $C 'Save'}
                'Add' {
                    $null=Invoke-AiPickerOperation $IO $C 'Add'
                }
                'Remove' {
                    $selected=Select-AiAccount $IO $C 'Remove one saved account'
                    if($null -ne $selected -and (Confirm-AiMenu $IO @(('Confirm local-only removal: '+$C.Provider),
                        'Native login remains; no logout/revocation. Delete saved copy/usage only.',('Account: '+$selected.Label)))) {
                        $null=Invoke-AiPickerOperation $IO $C 'Remove' $selected.Id $true
                    }
                }
                'Recover' {
                    if(Confirm-AiMenu $IO @('Restore/complete the pending owned operation? External conflicts will be preserved.')) {
                        Assert-AiReady $C
                        $lock=Enter-AiLock $C
                        try {$null=Restore-AiTransaction $C (Read-AiProtected $C 'pending.journal')} finally {Exit-AiLock $lock}
                    }
                }
                {$_ -in @('Enable','Disable')} {
                    Show-AiMessage $IO (Get-AiCollectorPreview $C)
                    # Never offer a confirmation that could imply the blocked collector works.
                    & $C.CollectionCapability
                    if(Confirm-AiMenu $IO @($action+' collection with the previewed user statusLine key and owned receipt?')) {
                        $command=Get-AiCollectorCommand
                        Set-AiCollectorSetting $C (Join-Path $C.Home 'settings.json') $command ($action -eq 'Enable')
                    }
                }
            }
        } catch {
            if($_.Exception.Message -eq 'UserCancelled'){throw}
            Show-AiMessage $IO @('Action refused/failed: '+(Get-AiSafeError $_.Exception.Message))
        }
    }
}

function Invoke-AiPicker($IO,$Factory,[string]$Provider='') {
    try {
        & $IO.Begin
        if($Provider){Show-AiProvider $IO (& $Factory $Provider);return 0}
        while($true) {
            $r=Read-AiMenu $IO @('AI Switch - account picker') @(
                @{Kind='codex';Label='Codex';Detail=''},@{Kind='claude';Label='Claude (deferred)';Detail=''},@{Kind='Exit';Label='Exit';Detail=''})
            if($r.Kind -eq 'Back' -or $r.Item.Kind -eq 'Exit'){return 0}
            Show-AiProvider $IO (& $Factory $r.Item.Kind)
        }
    } catch {
        if($_.Exception.Message -eq 'UserCancelled'){return 130}
        return 1
    } finally {& $IO.End}
}

function Start-AiPicker {
    param([ValidateSet('','codex','claude')][string]$Provider='')
    if([Console]::IsInputRedirected -or [Console]::IsOutputRedirected){return 2}
    $io=New-AiConsoleIO
    return Invoke-AiPicker $io {param($P) $c=New-AiNativeContext $P;$c.Available=$null -ne (Get-Command ($P+'.exe') -CommandType Application -ErrorAction SilentlyContinue);return $c} $Provider
}
