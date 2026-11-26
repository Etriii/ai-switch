function ConvertTo-AiPercent($Value) {
    if($Value -isnot [byte] -and $Value -isnot [int] -and $Value -isnot [long] -and
       $Value -isnot [double] -and $Value -isnot [decimal]){return $null}
    $v=[double]$Value
    if([double]::IsNaN($v) -or [double]::IsInfinity($v) -or $v -lt 0 -or $v -gt 100){return $null}
    return $v
}

function ConvertTo-AiReset($Value) {
    if($Value -isnot [int] -and $Value -isnot [long] -and $Value -isnot [double]){return $null}
    if([double]::IsNaN([double]$Value) -or [double]::IsInfinity([double]$Value) -or
       [Math]::Truncate([double]$Value) -ne [double]$Value){return $null}
    try {return [DateTimeOffset]::FromUnixTimeSeconds([long]$Value).UtcDateTime.ToString('o')} catch {return $null}
}

function ConvertTo-AiQuotaWindows($Windows) {
    $result=@()
    foreach($w in $Windows) {
        if($w -isnot [hashtable]){continue}
        $used=$null;$reset=$null;$minutes=$null;$bucket='Unknown';$window='Unknown'
        if($w.ContainsKey('Used')){$used=ConvertTo-AiPercent $w.Used}
        if($w.ContainsKey('Minutes') -and ($w.Minutes -is [int] -or $w.Minutes -is [long]) -and $w.Minutes -gt 0){$minutes=$w.Minutes}
        if($w.ContainsKey('Bucket') -and $w.Bucket -is [string]){$bucket=ConvertTo-AiDisplay $w.Bucket}
        if($w.ContainsKey('Window') -and $w.Window -is [string]){$window=ConvertTo-AiDisplay $w.Window}
        if($w.ContainsKey('Reset') -and $w.Reset -is [string]) {
            $parsed=[DateTimeOffset]::MinValue
            if([DateTimeOffset]::TryParse($w.Reset,[Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::AssumeUniversal,[ref]$parsed)){$reset=$parsed.UtcDateTime.ToString('o')}
        }
        $result+=@{Bucket=$bucket;Window=$window;Minutes=$minutes;Used=$used;Reset=$reset}
    }
    return ,$result
}

function ConvertTo-AiCodexWindows($Response) {
    if($Response -isnot [hashtable]){Stop-Ai 'ProtocolInvalid'}
    $buckets=@{}
    if($Response.ContainsKey('rateLimitsByLimitId') -and $Response.rateLimitsByLimitId -is [hashtable]) {
        $buckets=$Response.rateLimitsByLimitId
    }
    if($buckets.Count -eq 0 -and $Response.ContainsKey('rateLimits') -and $Response.rateLimits -is [hashtable]) {
        $buckets=@{'default'=$Response.rateLimits}
    }
    $windows=@()
    foreach($key in ($buckets.Keys|Sort-Object)) {
        $bucket=$buckets[$key]
        if($bucket -isnot [hashtable]){continue}
        foreach($name in @('primary','secondary')) {
            if(-not $bucket.ContainsKey($name) -or $bucket[$name] -isnot [hashtable]){continue}
            $w=$bucket[$name];$minutes=$null
            if($w.ContainsKey('windowDurationMins') -and $w.windowDurationMins -is [int] -and $w.windowDurationMins -gt 0){$minutes=$w.windowDurationMins}
            $used=$null;$reset=$null
            if($w.ContainsKey('usedPercent')){$used=ConvertTo-AiPercent $w.usedPercent}
            if($w.ContainsKey('resetsAt')){$reset=ConvertTo-AiReset $w.resetsAt}
            $windows+=@{Bucket=(ConvertTo-AiDisplay $key);Window=$name;Minutes=$minutes;Used=$used;Reset=$reset}
        }
    }
    return ,$windows
}

function Test-AiQuotaWindows($Left,$Right) {
    if($Left.Count -ne $Right.Count){return $false}
    for($i=0;$i -lt $Left.Count;$i++) {
        foreach($key in @('Bucket','Window','Minutes','Used','Reset')) {
            if($Left[$i][$key] -cne $Right[$i][$key]){return $false}
        }
    }
    return $true
}

function Set-AiRecordQuota($C,$Record,$Windows,[string]$Source,[string]$ErrorCode='') {
    $Windows=ConvertTo-AiQuotaWindows $Windows
    $now=(& $C.Clock).ToUniversalTime().ToString('o')
    $quota=@{Source=$Source;Success=$null;Attempt=$now;Error='';Windows=@()}
    if($Record.ContainsKey('Quota')){$quota=$Record.Quota}
    if($ErrorCode){$quota.Attempt=$now;$quota.Error=Get-AiSafeError $ErrorCode}
    else {
        $same=$Source -eq 'Claude status line' -and $quota.Source -eq $Source -and
            (Test-AiQuotaWindows $quota.Windows $Windows)
        if(-not $same){$quota.Success=$now}
        $quota.Source=$Source;$quota.Windows=$Windows;$quota.Attempt=$now;$quota.Error=''
    }
    $Record.Quota=$quota
}

function Set-AiQuota($C,[string]$Id,$Windows,[ValidateSet('Codex app-server','Claude status line')][string]$Source,[string]$ErrorCode='') {
    Assert-AiReady $C
    $lock=Enter-AiLock $C
    try {
        if(Test-AiPending $C){Stop-Ai 'RecoveryRequired'}
        $record=$null
        foreach($r in (Get-AiRecords $C)){if($r.Id -eq $Id){$record=$r}}
        if($null -eq $record){Stop-Ai 'RecordMissing'}
        Set-AiRecordQuota $C $record $Windows $Source $ErrorCode
        Write-AiProtected $C ($Id+'.record') $record
    } finally {Exit-AiLock $lock}
}

function Format-AiQuota($Quota,[DateTime]$Now=[DateTime]::UtcNow,[TimeZoneInfo]$Zone=[TimeZoneInfo]::Local) {
    if($null -eq $Quota){return 'Unknown'}
    if($Quota -isnot [hashtable] -or -not $Quota.ContainsKey('Success') -or -not $Quota.ContainsKey('Source') -or
       -not $Quota.ContainsKey('Windows') -or -not $Quota.ContainsKey('Error')){return 'Unknown; invalid cached observation'}
    if(-not $Quota.Success){return ('Unknown; check error: '+$Quota.Error)}
    try {$success=[DateTime]::Parse($Quota.Success).ToUniversalTime()} catch {return 'Unknown; invalid cached observation'}
    $age=[Math]::Max(0,[long]($Now.ToUniversalTime()-$success).TotalSeconds)
    $state='Snapshot';if($Quota.Source -eq 'Claude status line'){$state='Cached / Last observed'}
    elseif($age -gt 300){$state='Stale'}
    $parts=@($state+'; '+$Quota.Source+'; age '+$age+'s')
    $windows=ConvertTo-AiQuotaWindows $Quota.Windows
    foreach($w in $windows) {
        $used=ConvertTo-AiPercent $w.Used;$remaining='Unknown'
        if($null -ne $used){$remaining=('{0:0.##}% remaining' -f (100-$used))}
        $duration='duration Unknown';if($null -ne $w.Minutes){$duration=[string]$w.Minutes+' min'}
        $reset='reset Unknown'
        if($w.Reset) {
            $utc=[DateTime]::Parse($w.Reset).ToUniversalTime()
            $seconds=[long]($utc-$Now.ToUniversalTime()).TotalSeconds
            $local=[TimeZoneInfo]::ConvertTimeFromUtc($utc,$Zone)
            $offset=$Zone.GetUtcOffset($utc)
            $reset='reset '+$local.ToString('yyyy-MM-dd HH:mm')+' '+$Zone.Id+' (UTC'+$offset.ToString()+')'
            if($seconds -le 0){$reset+='; Needs refresh';$remaining='Needs refresh'}
            else {$reset+='; in '+[TimeSpan]::FromSeconds($seconds).ToString()}
        }
        $parts+=($w.Bucket+'/'+$w.Window+': '+$remaining+'; '+$duration+'; '+$reset)
    }
    if($windows.Count -eq 0){$parts+='windows Unknown'}
    if($Quota.Error){$parts+=('check error: '+$Quota.Error)}
    return $parts -join ' | '
}

function Read-AiClaudeProjection([string]$Text) {
    if($Text.Length -gt 65536){Stop-Ai 'CollectorOversized'}
    $v=ConvertFrom-AiJson $Text
    if($v -isnot [hashtable] -or -not $v.ContainsKey('session_id') -or
       $v.session_id -isnot [string] -or $v.session_id -notmatch '^[a-zA-Z0-9-]{1,128}$'){Stop-Ai 'CollectorInvalid'}
    $windows=@()
    if($v.ContainsKey('rate_limits') -and $v.rate_limits -is [hashtable]) {
        foreach($name in @('five_hour','seven_day')) {
            if(-not $v.rate_limits.ContainsKey($name) -or $v.rate_limits[$name] -isnot [hashtable]){continue}
            $w=$v.rate_limits[$name];$used=$null;$reset=$null
            if($w.ContainsKey('used_percentage')){$used=ConvertTo-AiPercent $w.used_percentage}
            if($w.ContainsKey('resets_at')){$reset=ConvertTo-AiReset $w.resets_at}
            $windows+=@{Bucket='subscription';Window=$name;Minutes=$null;Used=$used;Reset=$reset}
        }
    }
    # No transcript path, token, model, cost or raw payload is returned or persisted.
    return @{Session=$v.session_id;Windows=$windows}
}

function Invoke-AiClaudeCollector([IO.TextReader]$Reader) {
    # Installed metadata has no proven immutable account/home association (B03).
    # Parsing is bounded even on a hostile callback; no provider, network or store is opened.
    try {$text=[AiSwitch.Input]::Read($Reader,65536,1000);$null=Read-AiClaudeProjection $text}
    catch {
        if($_.Exception.ToString().Contains('CollectorOversized')){return 'Skipped: CollectorOversized'}
        if($_.Exception.ToString().Contains('CollectorTimeout')){return 'Skipped: CollectorTimeout'}
        return 'Skipped: CollectorInvalid'
    }
    return 'Skipped: ClaudeProvenanceUnverified'
}
