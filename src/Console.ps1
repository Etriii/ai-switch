function ConvertTo-AiDisplay($Value) {
    if($null -eq $Value){return ''}
    # Block terminal escapes, controls and bidi formatting in provider labels and paths.
    return [regex]::Replace([string]$Value,'[\p{Cc}\p{Cf}]','?')
}

function Get-AiErrorMessage($ErrorObject) {
    $code=Get-AiSafeError $ErrorObject.Message
    $reason='';if($ErrorObject.Data.Contains('AiReason')){$reason=[string]$ErrorObject.Data['AiReason']}
    $lines=switch($code) {
        'UnsupportedBackend' {
            switch($reason) {
                'CustomProvider' {@('Codex is configured for a custom provider.',
                    'For standard ChatGPT accounts, use these top-level settings in config.toml:',
                    'model_provider = "openai"','cli_auth_credentials_store = "file"',
                    'Remove custom model_providers definitions and authentication overrides from the effective configuration.')}
                'CredentialStore' {@('Codex must explicitly use file credential storage.',
                    'Set cli_auth_credentials_store = "file" at the top level of config.toml.',
                    'Then sign in with the official codex login if that store has no ChatGPT login.')}
                'AuthOverride' {@('Authentication environment overrides are active.',
                    'Use a terminal without OPENAI, CODEX authentication or Azure overrides for ChatGPT account switching.')}
                'ManagedConfiguration' {@('Managed requirements or unresolved configuration prevent switching.',
                    'This adapter requires unmanaged user/system configuration for standard ChatGPT accounts.')}
                'ConfigurationLayer' {@('A project or unsupported configuration layer is active.',
                    'Run from a folder without project overrides; only user/system configuration is supported.')}
                'AuthenticationOptions' {@('An authentication override or profile is configured.',
                    'This adapter requires standard OpenAI routing without profiles, custom authentication or workspace overrides.')}
                default {@('This authentication backend is not supported.',
                    'Codex switching requires standard OpenAI/ChatGPT routing and explicit file credential storage.')}
            }
        }
        'ProviderBusy' {@('Close Codex sessions, background services and Node processes, then retry.',
            'Switching is paused while another process could write credentials.')}
        'NativeCodexUnverified' {@('The installed Codex executable is missing or has not been verified for this adapter.',
            'This release supports the inspected Codex CLI 0.172.0 binary only.')}
        'NativeVersionUnsupported' {@('The Codex executable changed. This adapter requires the inspected Codex CLI 0.172.0 binary.')}
        'UsageActiveAccount' {@('Usage refresh is available for inactive saved accounts only.',
            'Refreshing this login separately could invalidate the active credentials. Cached usage is retained.')}
        'UsageIsolationUnverified' {@('This login cannot be safely refreshed in isolation. Cached usage is retained.')}
        'RecoveryRequired' {@('A pending operation needs recovery before account actions can continue.')}
        'ProviderLocked' {@('Another AI Switch operation is running. Wait for it to finish, then retry.')}
        'IdentityUnverified' {@('The native login identity could not be verified. Account actions remain unavailable.')}
        'LoginCancelled' {@('Login was cancelled. The previous native login is preserved.')}
        'ReauthenticationRequired' {@('The provider requires a new login for this saved account.')}
        default {@('The operation could not complete. Existing safety checks remain in effect.')}
    }
    return @($lines)+@('Error: '+$code)
}

function Get-AiProviderView($C) {
    if($C.ContainsKey('Deferred') -and $C.Deferred) {
        return @{Header=@('Claude support is deferred from this release.',
            'Use the official claude command and native /usage.',
            'Account switching and usage collection are unavailable.');
            Items=@(@{Kind='Back';Label='Back';Detail=''});Native='Unknown';Reason='NativeClaudeUnverified'}
    }
    $reason='';$guidance=@();$records=@();$identity=$null;$native='Unknown';$pending=$false
    try {$pending=Test-AiPending $C} catch {$reason=Get-AiSafeError $_.Exception.Message;$guidance=Get-AiErrorMessage $_.Exception}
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
    } catch {$reason=Get-AiSafeError $_.Exception.Message;$guidance=Get-AiErrorMessage $_.Exception}
    $header=@(('AI Switch / '+(Get-Culture).TextInfo.ToTitleCase($C.Provider)),('Current login: '+$native))
    if(-not $C.Available){$header+='Provider executable missing.'}
    if($reason){
        $header+=@('Switching unavailable',$guidance[0])
        return @{Header=$header;Items=@(
            @{Kind='Explain';Label='View setup instructions';Detail='Read the reason and next steps.'},
            @{Kind='Retry';Label='Check again';Detail='Recheck after resolving the setup or closing provider processes.'},
            @{Kind='Back';Label='Back';Detail=''});Native=$native;Reason=$reason;
            Guidance=(@($guidance)+@('Home: '+(ConvertTo-AiDisplay $C.Home),'Configuration and credentials have not been changed.'))}
    }
    if($pending){
        $header+='Pending recovery: account actions are paused.'
        return @{Header=$header;Items=@(
            @{Kind='Recover';Label='Review pending recovery';Detail='Explicit confirmation required.'},
            @{Kind='Back';Label='Back';Detail=''});Native=$native;Reason=''}
    }
    $items=@()
    foreach($r in ($records|Sort-Object {$_.Id})) {
        $active=Test-AiIdentity $identity $r.Identity
        $label=ConvertTo-AiDisplay $r.Identity.Display
        $prefix='';if($active){$prefix='* '}
        $q=$null;if($r.ContainsKey('Quota')){$q=$r.Quota}
        $items+=@{Kind='Account';Id=$r.Id;Label=($prefix+$label+' ['+$r.Id.Substring(0,8)+']');
            Detail=('Usage: '+(Format-AiQuota $q (& $C.Clock)));Record=$r}
    }
    if($items.Count -eq 0 -and -not $reason){$header+='No saved accounts.'}
    if($native.StartsWith('Unmanaged')){$items+=@{Kind='Save';Label='Save current login';Detail='Import the verified native identity before switching away.'}}
    $actions=@('Add');if($records.Count -gt 0){$actions+=@('Remove','Refresh')}
    foreach($a in $actions) {
        $labels=@{Add='Add account';Remove='Remove saved account';Refresh='Refresh usage'}
        $details=@{Add='Sign in through the official CLI; preserve the current saved login.';
            Remove='Delete one saved copy after confirmation. Native login stays signed in.';
            Refresh='Refresh usage for one inactive saved account.'}
        $items+=@{Kind=$a;Label=$labels[$a];Detail=$details[$a]}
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
    $drawing=@{Rows=0}
    return @{
        Begin={ [Console]::TreatControlCAsInput=$true;[Console]::CursorVisible=$false;[Console]::Clear();$drawing.Rows=0 }.GetNewClosure();
        End={ [Console]::CursorVisible=$original.Cursor;[Console]::TreatControlCAsInput=$original.Control;[Console]::ForegroundColor=$original.Color }.GetNewClosure();
        Read={
            $k=[Console]::ReadKey($true)
            if(($k.Modifiers -band [ConsoleModifiers]::Control) -and $k.Key -eq 'C'){return 'Cancel'}
            switch($k.Key){UpArrow{'Up'} DownArrow{'Down'} Home{'Home'} End{'End'} PageUp{'PageUp'} PageDown{'PageDown'} Enter{'Enter'} Escape{'Esc'} R{'Refresh'} U{'Details'} default{'Ignore'}}
        };
        Size={ @{Width=[Math]::Max(20,[Console]::WindowWidth);Height=[Math]::Max(8,[Console]::WindowHeight)} };
        Draw={param([string[]]$Lines)
            $width=[Math]::Max(1,[Console]::WindowWidth-1)
            $count=[Math]::Min([Console]::WindowHeight-1,[Math]::Max($drawing.Rows,$Lines.Count))
            for($row=0;$row -lt $count;$row++) {
                [Console]::SetCursorPosition(0,$row)
                $text='';if($row -lt $Lines.Count){$text=[string]$Lines[$row]}
                [Console]::Write($text.Substring(0,[Math]::Min($width,$text.Length)).PadRight($width))
            }
            $drawing.Rows=$Lines.Count
            [Console]::SetCursorPosition(0,[Math]::Min($count,[Console]::WindowHeight-1))
        }.GetNewClosure()
    }
}

function Get-AiMenuFrame($Header,$Items,[int]$Index,[int]$Width,[int]$Height,[bool]$Refresh=$false) {
    # Leave the last terminal row free to keep the frame from scrolling.
    $lines=@();$width=[Math]::Max(10,$Width-1)
    foreach($h in $Header) {
        $safe=ConvertTo-AiDisplay $h
        for($p=0;$p -lt $safe.Length;$p+=$width){$lines+=$safe.Substring($p,[Math]::Min($width,$safe.Length-$p))}
    }
    $limit=[Math]::Max(1,$Height-7)
    if($lines.Count -gt $limit){$lines=@($lines|Select-Object -First $limit)}
    # Reserve room for section headings, pagination, detail, controls and the terminal margin.
    $space=[Math]::Max(1,$Height-$lines.Count-7)
    $start=[Math]::Max(0,$Index-[int]($space/2));$start=[Math]::Min($start,[Math]::Max(0,$Items.Count-$space))
    $group='Actions';if($Items[$start].Kind -eq 'Account'){$group='Saved accounts (* current)'}
    $lines+=('--- '+$group+' ---')
    for($i=$start;$i -lt [Math]::Min($Items.Count,$start+$space);$i++) {
        $prefix='  ';if($i -eq $Index){$prefix='> '}
        $s=$prefix+(ConvertTo-AiDisplay $Items[$i].Label)
        $lines+=$s.Substring(0,[Math]::Min($width,$s.Length))
        if($i+1 -lt [Math]::Min($Items.Count,$start+$space) -and $Items[$i].Kind -eq 'Account' -and $Items[$i+1].Kind -ne 'Account' -and $lines.Count -lt $Height-5){$lines+='--- Actions ---'}
    }
    if($start -gt 0 -or $start+$space -lt $Items.Count){$lines+=('Showing '+($start+1)+'-'+[Math]::Min($Items.Count,$start+$space)+' of '+$Items.Count)}
    if($Items[$Index].Detail -and $lines.Count -lt $Height-2){$lines+=('  '+(ConvertTo-AiDisplay $Items[$Index].Detail))}
    $footer='Up/Down move | Enter select | Esc back'
    if($Items[$Index].Kind -eq 'Account'){$footer='Up/Down | Enter switch | Esc back | U usage'}
    if($Refresh){$footer+=' | R refresh'}
    $footer+=' | Ctrl+C quit'
    if($width -lt 75){$footer='Up/Down Enter Esc Ctrl+C';if($Refresh){$footer+=' R'};if($Items[$Index].Kind -eq 'Account'){$footer+=' U'}}
    $lines+=$footer
    $frame=@()
    foreach($line in $lines){$frame+=$line.Substring(0,[Math]::Min($width,$line.Length))}
    return ,$frame
}

function Read-AiMenu($IO,$Header,$Items,[int]$Index=0,[bool]$Refresh=$false) {
    if($Items.Count -eq 0){return @{Kind='Back'}}
    $Index=[Math]::Min($Index,$Items.Count-1)
    while($true) {
        $size=& $IO.Size
        & $IO.Draw (Get-AiMenuFrame $Header $Items $Index $size.Width $size.Height $Refresh)
        switch((& $IO.Read)) {
            'Cancel'{Stop-Ai 'UserCancelled'}
            'Esc'{return @{Kind='Back'}}
            'Up'{$Index=[Math]::Max(0,$Index-1)}
            'Down'{$Index=[Math]::Min($Items.Count-1,$Index+1)}
            'Home'{$Index=0}
            'End'{$Index=$Items.Count-1}
            'PageUp'{$Index=[Math]::Max(0,$Index-[Math]::Max(1,$size.Height-8))}
            'PageDown'{$Index=[Math]::Min($Items.Count-1,$Index+[Math]::Max(1,$size.Height-8))}
            'Enter'{return @{Kind='Select';Item=$Items[$Index];Index=$Index}}
            'Details'{if($Items[$Index].Kind -eq 'Account'){Show-AiMessage $IO (@($Items[$Index].Label)+@($Items[$Index].Detail -split ' \| ')) 'Account usage'}}
            'Refresh'{if($Refresh){return @{Kind='Refresh';Item=$Items[$Index];Index=$Index}}}
        }
    }
}

function Show-AiMessage($IO,$Lines,[string]$Title='Details') {
    $offset=0
    while($true) {
        $size=& $IO.Size;$width=[Math]::Max(1,$size.Width-1);$rows=@()
        foreach($line in $Lines) {
            $safe=ConvertTo-AiDisplay $line
            if(-not $safe){$rows+='';continue}
            for($p=0;$p -lt $safe.Length;$p+=$width){$rows+=$safe.Substring($p,[Math]::Min($width,$safe.Length-$p))}
        }
        $space=[Math]::Max(1,$size.Height-4);$last=[Math]::Max(0,$rows.Count-$space)
        $offset=[Math]::Min($offset,$last)
        $frame=@((ConvertTo-AiDisplay $Title),'')+@($rows|Select-Object -Skip $offset -First $space)
        $footer='Enter/Esc back | Ctrl+C quit';if($last -gt 0){$footer='Up/Down scroll | '+$footer}
        if($width -lt 50){$footer='Enter/Esc Ctrl+C';if($last -gt 0){$footer='Up/Down Enter/Esc Ctrl+C'}}
        $frame+=@($footer)
        & $IO.Draw @($frame|ForEach-Object {$_.Substring(0,[Math]::Min($width,$_.Length))})
        switch((& $IO.Read)) {
            'Cancel'{Stop-Ai 'UserCancelled'}
            'Enter'{return}
            'Esc'{return}
            'Up'{$offset=[Math]::Max(0,$offset-1)}
            'Down'{$offset=[Math]::Min($last,$offset+1)}
            'PageUp'{$offset=[Math]::Max(0,$offset-$space)}
            'PageDown'{$offset=[Math]::Min($last,$offset+$space)}
            'Home'{$offset=0}
            'End'{$offset=$last}
        }
    }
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
    $index=0;$notice=''
    while($true) {
        $view=Get-AiProviderView $C
        $header=$view.Header;if($notice){$header+=($notice);$notice=''}
        $r=Read-AiMenu $IO $header $view.Items $index (-not [bool]$view.Reason)
        if($r.Kind -eq 'Back' -or $r.Item.Kind -eq 'Back'){return}
        $index=$r.Index;$item=$r.Item;$action=$item.Kind
        try {
            if($r.Kind -eq 'Refresh' -or $action -eq 'Refresh') {
                $account=$item
                if($item.Kind -ne 'Account'){$account=Select-AiAccount $IO $C 'Refresh usage for one account'}
                if($null -eq $account){continue}
                $message='Codex refresh unavailable for this backend. Cache retained.'
                if($C.Provider -eq 'codex' -and $C.Backend -eq 'codex-chatgpt-file-v1') {
                    & $IO.Draw @('Refreshing usage for the selected account...')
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
                'Explain' {Show-AiMessage $IO $view.Guidance 'Codex setup'}
                'Retry' {continue}
                'Account' {
                    & $IO.Draw @('Switching to the selected account...')
                    $result=Invoke-AiPickerOperation $IO $C 'Activate' $item.Id
                    $notice='Account switched. Launch Codex to use it.'
                    if($result.Status -eq 'AlreadyActive'){$notice='This account is already active.'}
                    if($result.Status -eq 'Cancelled'){$notice='Switch cancelled.'}
                }
                'Save' {$null=Invoke-AiPickerOperation $IO $C 'Save';$notice='Current login saved.'}
                'Add' {
                    & $IO.Draw @('Preparing official Codex login...')
                    $result=Invoke-AiPickerOperation $IO $C 'Add'
                    $notice='Account added and activated.'
                    if($result.Status -eq 'Cancelled'){$notice='Add account cancelled.'}
                }
                'Remove' {
                    $selected=Select-AiAccount $IO $C 'Remove one saved account'
                    if($null -ne $selected -and (Confirm-AiMenu $IO @(('Confirm local-only removal: '+$C.Provider),
                        'Native login remains; no logout/revocation. Delete saved copy/usage only.',('Account: '+$selected.Label)))) {
                        $null=Invoke-AiPickerOperation $IO $C 'Remove' $selected.Id $true
                        $notice='Saved copy removed. Native login is unchanged.'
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
            Show-AiMessage $IO (Get-AiErrorMessage $_.Exception) 'Action unavailable'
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
