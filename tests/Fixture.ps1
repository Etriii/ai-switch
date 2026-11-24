function New-FixtureContext([string]$Root, [string]$Provider) {
    $Root=[IO.Path]::GetFullPath($Root)
    $temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')+'\'
    if (-not $Root.StartsWith($temp,[StringComparison]::OrdinalIgnoreCase) -or
        $Root.Substring($temp.Length) -notmatch '^ai-switch-test-[a-f0-9]{32}\\[a-zA-Z0-9\\-]+$') { throw 'FixtureEscape' }
    $cursor=$Root
    while($cursor) {
        if ((Test-Path -LiteralPath $cursor) -and ((Get-Item -LiteralPath $cursor -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'FixtureEscape' }
        $cursor=[IO.Path]::GetDirectoryName($cursor)
    }
    $store = Join-Path $Root 'store'
    $native = Join-Path $Root 'native'
    [IO.Directory]::CreateDirectory($native) | Out-Null
    $boundary = {
        param($Path)
        $full = [IO.Path]::GetFullPath($Path)
        if (-not $full.StartsWith($Root + '\',[StringComparison]::OrdinalIgnoreCase)) { throw 'FixtureEscape' }
    }.GetNewClosure()
    $c = @{
        Provider=$Provider;Backend=('synthetic-' + $Provider + '-file-cache-v1');Home=$native;Store=$store;
        Resources=@(@{Id='credential';Kind='File';Path=(Join-Path $native 'credential.json')},
            @{Id='identity-cache';Kind='JsonFields';Path=(Join-Path $native 'shared.json');Fields=@('oauthAccount')});
        PathBoundary=$boundary;Capability={};Processes={ $false };
        Observe={param($States)
            if (-not $States['credential'].Exists) { return $null }
            $v=ConvertFrom-AiJson ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($States['credential'].Data)))
            if (-not $v.ContainsKey('refresh') -or -not $v.ContainsKey('unknown')) { Stop-Ai 'IdentityUnverified' }
            $s=ConvertFrom-AiJson ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($States['identity-cache'].Data)))
            if ($s.oauthAccount.user -cne $v.user -or $s.oauthAccount.workspace -cne $v.workspace) { Stop-Ai 'IdentityMismatch' }
            return @{User=$v.user;Account=$v.account;Workspace=$v.workspace;Display='Same display label'}
        };
        Login={ Stop-Ai 'FixtureLoginNotConfigured' };Clock={ [DateTime]'2026-11-25T00:00:00Z' };
        BeforeWrite={param($Path)};Checkpoint={param($Name)};
        Protect={param([byte[]]$Bytes) return ,([Security.Cryptography.ProtectedData]::Protect($Bytes,$null,[Security.Cryptography.DataProtectionScope]::CurrentUser))};
        Unprotect={param([byte[]]$Bytes) return ,([Security.Cryptography.ProtectedData]::Unprotect($Bytes,$null,[Security.Cryptography.DataProtectionScope]::CurrentUser))}
    }
    return $c
}

function New-FixtureSnapshot($C, [string]$User, [string]$Marker, [string]$Workspace='workspace-one') {
    $v=@{user=$User;account=('account-'+$User);workspace=$Workspace;access=$Marker;refresh=($Marker+'-refresh');
        unknown=@{rotation=7;future=@('keep',@{value=42})}}
    $bytes=[Text.Encoding]::UTF8.GetBytes(($v|ConvertTo-Json -Depth 20 -Compress))
    return @{'credential'=@{Exists=$true;Data=[Convert]::ToBase64String($bytes)};
        'identity-cache'=@{Fields=@{oauthAccount=@{Exists=$true;Value=@{user=$User;workspace=$Workspace;cacheFuture='retain'}}}}}
}

function Set-FixtureNative($C, $Snapshot) {
    $before=Get-AiNativeState $C
    $after=Get-AiDesiredState $C $Snapshot $before
    foreach($r in $C.Resources) { Write-AiFile $C $r.Path $after[$r.Id] $before[$r.Id] }
}

function Set-FixtureLogin($C, $Snapshot, [int]$ExitCode=0, [switch]$Child) {
    $C.FixtureLogin=@{Snapshot=$Snapshot;ExitCode=$ExitCode;Child=$Child.IsPresent;Path=(Join-Path $PSScriptRoot 'fake-login.ps1')}
    $C.Login={
        param($Context,$Journal)
        Set-AiNativePlan $Context $Journal (Get-AiDesiredState $Context $Context.FixtureLogin.Snapshot $Journal.Before)
        if ($Context.FixtureLogin.Child) {
            $si=New-FixtureProcessInfo $Context
            $si.Arguments='-NoProfile -ExecutionPolicy Bypass -File "'+$Context.FixtureLogin.Path+'" -ExitCode '+$Context.FixtureLogin.ExitCode
            $p=[Diagnostics.Process]::Start($si)
            try { $p.WaitForExit(); return $p.ExitCode } finally { $p.Dispose() }
        }
        return $Context.FixtureLogin.ExitCode
    }
}

function New-FixtureProcessInfo($C) {
    $info=New-Object Diagnostics.ProcessStartInfo
    $info.FileName=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $info.UseShellExecute=$false
    $info.RedirectStandardInput=$false;$info.RedirectStandardOutput=$false;$info.RedirectStandardError=$false
    foreach($name in @($info.EnvironmentVariables.Keys)) {
        if($name -match '^(CODEX|CLAUDE|ANTHROPIC|OPENAI)_'){$info.EnvironmentVariables.Remove($name)}
    }
    $info.EnvironmentVariables['CODEX_HOME']=$C.Home
    $info.EnvironmentVariables['CLAUDE_CONFIG_DIR']=$C.Home
    $info.EnvironmentVariables['LOCALAPPDATA']=Join-Path ([IO.Path]::GetDirectoryName($C.Home)) 'local'
    return $info
}
