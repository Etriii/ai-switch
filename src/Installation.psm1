Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security
. "$PSScriptRoot/Storage.ps1"
. "$PSScriptRoot/Providers.ps1"
. "$PSScriptRoot/Protocol.ps1"
. "$PSScriptRoot/Codex.ps1"
. "$PSScriptRoot/CollectorSettings.ps1"
$script:RuntimeManifest=Import-PowerShellDataFile (Join-Path $PSScriptRoot '../runtime.psd1')

function Get-AiInstallationError([string]$Code) {
    if($Code -eq 'InstallDirectoryInvalid') {
        return 'Choose an absolute local folder, not a drive root or file. Semicolons, wildcard characters and relative paths are not supported.'
    }
    if($Code -eq 'InstallDirectoryRequired') {
        return 'An interactive terminal is required to choose a folder. For unattended use, provide -InstallDirectory with the destination folder.'
    }
    if($Code -eq 'CollectorRuntimeReference') {
        return 'CollectorRuntimeReference. Edit only statusLine in the effective Claude user settings.json: remove every invocation of the AI Switch app directory or replace it with an independent command. Preserve other keys, then rerun uninstall.ps1.'
    }
    if($Code -in @('InstallSourceInvalid','InstallVersionMismatch','InstallConflict','InstallReceiptInvalid',
        'InstallRecoveryConflict','InstallRecoveryRequired','InstallRemoving','InstallPathConflict','InstallRuntimeModified',
        'ProviderLocked','ReparsePoint','CollectorOwnershipConflict','ProtectedReadFailed','ExternalConflict')) {return $Code}
    return 'OperationFailed (diagnostics redacted)'
}

function ConvertTo-AiInstallationDirectory([string]$Value) {
    try {
        $value=[Environment]::ExpandEnvironmentVariables($Value.Trim().Trim('"'))
        if($value -notmatch '^[a-zA-Z]:[\\/]' -or $value.Substring(2) -match '[\x00-\x1f";<>|?*:]'){throw 'invalid'}
        $full=[IO.Path]::GetFullPath($value).TrimEnd('\','/')
        if($full.Length -le 3 -or [IO.File]::Exists($full)){throw 'invalid'}
        foreach($part in $full.Substring(3).Split('\')) {
            if($part -match '[ .]$' -or $part -match '^(?i:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)'){throw 'invalid'}
        }
        return $full
    } catch {Stop-Ai 'InstallDirectoryInvalid'}
}

function Get-AiDefaultInstallationDirectory {
    $app=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    if([IO.File]::Exists((Join-Path $app '.ai-switch-install.json'))) {
        return [IO.Path]::GetDirectoryName($app)
    }
    return Join-Path $env:LOCALAPPDATA 'AI Switch'
}

function Read-AiInstallationDirectory([scriptblock]$ReadDirectory) {
    if($null -eq $ReadDirectory) {
        if([Console]::IsInputRedirected -or [Console]::IsOutputRedirected){Stop-Ai 'InstallDirectoryRequired'}
        $ReadDirectory={param($Prompt) Read-Host $Prompt}
    }
    $default=Get-AiDefaultInstallationDirectory
    while($true) {
        $value=& $ReadDirectory ('AI Switch installation folder (Enter for '+$default+')')
        if([string]::IsNullOrWhiteSpace($value)){$value=$default}
        try {return ConvertTo-AiInstallationDirectory $value}
        catch {
            if($_.Exception.Message -ne 'InstallDirectoryInvalid'){throw}
            Write-Host (Get-AiInstallationError $_.Exception.Message)
        }
    }
}

function Assert-AiInstallPath($C,[string]$Path) {
    $full=[IO.Path]::GetFullPath($Path)
    if($full -ne $C.Root -and -not $full.StartsWith($C.Root+'\',[StringComparison]::OrdinalIgnoreCase)){Stop-Ai 'InstallConflict'}
    & $C.Boundary $full
    $cursor=$full
    while($cursor) {
        if((Test-Path -LiteralPath $cursor) -and ((Get-Item -LiteralPath $cursor -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)){Stop-Ai 'ReparsePoint'}
        $cursor=[IO.Path]::GetDirectoryName($cursor)
    }
}

function New-AiInstallationContext([string]$InstallDirectory=(Get-AiDefaultInstallationDirectory)) {
    $root=ConvertTo-AiInstallationDirectory $InstallDirectory
    $collector=New-AiNativeContext 'claude'
    $collector.Resources=@(@{Id='settings';Kind='File';Path=(Join-Path $collector.Home 'settings.json')})
    return @{Root=$root;Boundary={param($Path)};Copy={param($From,$To) [IO.File]::Copy($From,$To,$false)};
        ReadPath={
            $key=[Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment')
            try {if($null -eq $key){return ''};return [string]$key.GetValue('Path','',[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)}
            finally {if($null -ne $key){$key.Dispose()}}
        };
        WritePath={param($Value,$Expected)
            $key=[Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
            try {
                $current=[string]$key.GetValue('Path','',[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                if($current -cne $Expected){Stop-Ai 'InstallPathConflict'}
                $kind=[Microsoft.Win32.RegistryValueKind]::ExpandString
                if($key.GetValueNames() -contains 'Path'){$kind=$key.GetValueKind('Path')}
                if($kind -notin @([Microsoft.Win32.RegistryValueKind]::String,[Microsoft.Win32.RegistryValueKind]::ExpandString)){Stop-Ai 'InstallPathConflict'}
                $key.SetValue('Path',$Value,$kind)
            } finally {$key.Dispose()}
            if(-not ('AiSwitchEnvironment' -as [type])) {
                Add-Type 'using System; using System.Runtime.InteropServices; public static class AiSwitchEnvironment { [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessageTimeout(IntPtr w, uint m, UIntPtr p, string s, uint f, uint t, out UIntPtr r); }'
            }
            $result=[UIntPtr]::Zero
            [void][AiSwitchEnvironment]::SendMessageTimeout([IntPtr]0xffff,0x1a,[UIntPtr]::Zero,'Environment',2,1000,[ref]$result)
        };
        Confirm={param($Lines)
            if([Console]::IsInputRedirected -or [Console]::IsOutputRedirected){return $false}
            return (Read-Host 'Type UNINSTALL to confirm (anything else cancels)') -ceq 'UNINSTALL'
        };Checkpoint={param($Name)};Collector=$collector}
}

function Get-AiAssetManifest([string]$Source) {
    try {
        $m=Import-PowerShellDataFile (Join-Path $Source 'runtime.psd1')
        $actualAssets=($m.Assets|Sort-Object) -join '|'
        $expectedAssets=($script:RuntimeManifest.Assets|Sort-Object) -join '|'
        if($m.Schema -ne 1 -or $m.Version -notmatch '^\d+\.\d+\.\d+$' -or
            $actualAssets -cne $expectedAssets){throw 'invalid'}
        $seen=@{}
        foreach($asset in $m.Assets) {
            if($asset -notmatch '^(src/)?[a-zA-Z][a-zA-Z0-9.-]*\.(ps1|psm1|psd1|cmd|md)$' -or $seen.ContainsKey($asset)){throw 'invalid'}
            $seen[$asset]=$true
            $path=Join-Path $Source $asset
            $cursor=[IO.Path]::GetFullPath($path)
            while($cursor) {
                if((Test-Path -LiteralPath $cursor) -and ((Get-Item -LiteralPath $cursor -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'invalid'}
                $cursor=[IO.Path]::GetDirectoryName($cursor)
            }
            if(-not [IO.File]::Exists($path)){throw 'invalid'}
            if($asset -match '\.ps(m)?1$') {
                $tokens=$null;$errors=$null
                [Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$errors)|Out-Null
                if(@($errors).Count){throw 'invalid'}
            }
        }
        foreach($required in @('ai-switch.ps1','ai-switch.cmd','install.ps1','uninstall.ps1','runtime.psd1','src/Installation.psm1')) {
            if(-not $seen.ContainsKey($required)){throw 'invalid'}
        }
        return $m
    } catch {Stop-Ai 'InstallSourceInvalid'}
}

function Assert-AiRuntimeVersion([string]$Source,[string]$Version) {
    $info=New-Object Diagnostics.ProcessStartInfo
    $info.FileName=Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
    $info.UseShellExecute=$false
    $info.RedirectStandardInput=$true;$info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
    $info.Arguments='-NoProfile -ExecutionPolicy Bypass -File "'+(Join-Path $Source 'ai-switch.ps1')+'" --version'
    $p=[Diagnostics.Process]::Start($info)
    try {
        $p.StandardInput.Close();$output=$p.StandardOutput.ReadToEndAsync();$errors=$p.StandardError.ReadToEndAsync()
        if(-not $p.WaitForExit(8000)){Stop-Ai 'InstallVersionMismatch'}
        if($p.ExitCode -ne 0 -or $errors.Result.Length -ne 0 -or $output.Result.Trim() -cne ('ai-switch '+$Version)){Stop-Ai 'InstallVersionMismatch'}
    } finally {if(-not $p.HasExited){$p.Kill()};$p.Dispose()}
}

function Get-AiTree($C,[string]$Directory) {
    Assert-AiInstallPath $C $Directory
    $entries=@()
    if([IO.Directory]::Exists($Directory)) {
        foreach($path in [IO.Directory]::GetFileSystemEntries($Directory)) {
            Assert-AiInstallPath $C $path
            if([IO.Directory]::Exists($path)) {$entries+=@{Path=$path;Directory=$true};$entries+=@(Get-AiTree $C $path)}
            else {$entries+=@{Path=$path;Directory=$false}}
        }
    }
    return $entries
}

function Get-AiTreeHash($C,[string]$Directory) {
    if(-not [IO.Directory]::Exists($Directory)){return 'absent'}
    $rows=@(foreach($e in (Get-AiTree $C $Directory | Sort-Object {$_.Path})) {
        $relative=$e.Path.Substring($Directory.Length)
        if($e.Directory){'D '+$relative}
        else {'F '+$relative+' '+(Get-AiHash ([IO.File]::ReadAllBytes($e.Path)))+' '+(Get-AiAclText ([IO.File]::GetAccessControl($e.Path)))}
    })
    return Get-AiHash ([Text.Encoding]::UTF8.GetBytes(($rows -join "`n")))
}

function Remove-AiInstallTree($C,[string]$Path) {
    Assert-AiInstallPath $C $Path
    if([IO.Path]::GetDirectoryName($Path) -ne $C.Root -or [IO.Path]::GetFileName($Path) -notmatch '^\.app-(stage|backup)-[a-f0-9]{32}$'){Stop-Ai 'InstallConflict'}
    $null=@(Get-AiTree $C $Path)
    if([IO.Directory]::Exists($Path)){Remove-Item -LiteralPath $Path -Recurse -Force}
}

function Write-AiInstallJson($C,[string]$Path,$Value) {
    Assert-AiInstallPath $C $Path
    # Share creation-time private ACLs, state checks and atomic replacement with
    # the account writer; these metadata files contain only runtime ownership.
    $writer=@{Store=$C.Root;Resources=@();PathBoundary=$C.Boundary;BeforeWrite={param($Path)}}
    $state=@{Exists=$true;Data=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($Value|ConvertTo-Json -Depth 20)));Acl=''}
    Write-AiFile $writer $Path $state (Read-AiFile $writer $Path) -Protected
}

function Restore-AiInstallation($C) {
    $pending=Join-Path $C.Root 'install.pending.json';Assert-AiInstallPath $C $pending
    if(-not [IO.File]::Exists($pending)){return}
    try {$j=ConvertFrom-AiJson ([IO.File]::ReadAllText($pending))}catch{Stop-Ai 'InstallRecoveryConflict'}
    if($j.Schema -ne 1 -or $j.Id -notmatch '^[a-f0-9]{32}$' -or $j.Phase -notin @('Staging','Promoting')){Stop-Ai 'InstallRecoveryConflict'}
    $app=Join-Path $C.Root 'app';$stage=Join-Path $C.Root ('.app-stage-'+$j.Id);$backup=Join-Path $C.Root ('.app-backup-'+$j.Id)
    foreach($p in @($app,$stage,$backup)){Assert-AiInstallPath $C $p}
    $current=Get-AiTreeHash $C $app;$old=Get-AiTreeHash $C $backup
    if($j.Phase -eq 'Staging') {
        if($current -ne $j.Before -or $old -ne 'absent'){Stop-Ai 'InstallRecoveryConflict'}
        Remove-AiInstallTree $C $stage
    } elseif($current -eq $j.After -and -not [IO.Directory]::Exists($stage)) {
        if($old -ne 'absent' -and $old -ne $j.Before){Stop-Ai 'InstallRecoveryConflict'}
        Remove-AiInstallTree $C $backup
    } else {
        if($current -eq 'absent' -and $old -eq $j.Before -and $old -ne 'absent') {[IO.Directory]::Move($backup,$app)}
        elseif($current -ne $j.Before -or $old -ne 'absent'){Stop-Ai 'InstallRecoveryConflict'}
        if((Get-AiTreeHash $C $stage) -ne $j.After){Stop-Ai 'InstallRecoveryConflict'}
        Remove-AiInstallTree $C $stage
    }
    [IO.File]::Delete($pending)
}

function Read-AiInstallReceipt($C,$Manifest,[switch]$AllowMissing) {
    $app=Join-Path $C.Root 'app';$path=Join-Path $app '.ai-switch-install.json';Assert-AiInstallPath $C $path
    if(-not [IO.File]::Exists($path)){if($AllowMissing){return $null};Stop-Ai 'InstallReceiptInvalid'}
    try {
        $r=ConvertFrom-AiJson ([IO.File]::ReadAllText($path))
        if($r.Schema -ne 1 -or $r.Version -notmatch '^\d+\.\d+\.\d+$' -or $r.PathAdded -isnot [bool] -or $r.State -notin @('Installed','Removing') -or $r.Assets -isnot [hashtable]){throw 'invalid'}
        $expected=@($Manifest.Assets)
        # The original runtime predates the updater and release downloader assets.
        if($r.Version -eq '0.1.0' -and $r.Assets.Count -eq ($expected.Count-2)) {
            $expected=@($expected | Where-Object {$_ -notin @('get-ai-switch.ps1','src/Update.psm1')})
        }
        if($r.Assets.Count -ne $expected.Count){throw 'invalid'}
        foreach($asset in $expected){if(-not $r.Assets.ContainsKey($asset) -or $r.Assets[$asset] -notmatch '^[a-f0-9]{64}$'){throw 'invalid'}}
        return $r
    } catch {Stop-Ai 'InstallReceiptInvalid'}
}

function Test-AiPathEntry([string]$Value,[string]$App) {
    foreach($part in $Value.Split(';')) {
        $expanded=[Environment]::ExpandEnvironmentVariables($part.Trim().Trim('"')).TrimEnd('\','/')
        if($expanded -ieq $App){return $true}
    }
    return $false
}

function Invoke-AiInstall($C,[string]$Source) {
    $manifest=Get-AiAssetManifest $Source
    Assert-AiRuntimeVersion $Source $manifest.Version
    $app=Join-Path $C.Root 'app';Assert-AiInstallPath $C $app
    [IO.Directory]::CreateDirectory($C.Root)|Out-Null
    $lock=Enter-AiLock @{Provider='installation'}
    try {
        Restore-AiInstallation $C
        $receipt=Read-AiInstallReceipt $C $manifest -AllowMissing
        if($null -ne $receipt -and $receipt.State -eq 'Removing'){Stop-Ai 'InstallRemoving'}
        foreach($asset in $manifest.Assets) {
            if(($null -eq $receipt -or -not $receipt.Assets.ContainsKey($asset)) -and
                (Test-Path -LiteralPath (Join-Path $app $asset))){Stop-Ai 'InstallConflict'}
        }
        $beforePath=[string](& $C.ReadPath)
        $pathAdded= -not (Test-AiPathEntry $beforePath $app)
        if($null -ne $receipt -and $receipt.PathAdded){$pathAdded=$true}
        $id=[guid]::NewGuid().ToString('N');$stage=Join-Path $C.Root ('.app-stage-'+$id);$backup=Join-Path $C.Root ('.app-backup-'+$id)
        $pending=Join-Path $C.Root 'install.pending.json'
        $j=@{Schema=1;Id=$id;Phase='Staging';Before=(Get-AiTreeHash $C $app);After=''}
        Write-AiInstallJson $C $pending $j
        try {
            [IO.Directory]::CreateDirectory($stage)|Out-Null
            # Only manifest assets come from source. Existing unrelated installed files survive the directory promotion.
            foreach($e in (Get-AiTree $C $app)) {
                $to=Join-Path $stage $e.Path.Substring($app.Length+1);Assert-AiInstallPath $C $to
                if($e.Directory){[IO.Directory]::CreateDirectory($to)|Out-Null}
                else {[IO.File]::Copy($e.Path,$to,$false);[IO.File]::SetAccessControl($to,[IO.File]::GetAccessControl($e.Path))}
            }
            $hashes=@{}
            foreach($asset in $manifest.Assets) {
                $from=Join-Path $Source $asset;$to=Join-Path $stage $asset;Assert-AiInstallPath $C $to
                [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($to))|Out-Null
                if([IO.File]::Exists($to)){[IO.File]::Delete($to)}
                $hash=Get-AiHash ([IO.File]::ReadAllBytes($from))
                & $C.Copy $from $to
                if((Get-AiHash ([IO.File]::ReadAllBytes($to))) -ne $hash){Stop-Ai 'InstallSourceInvalid'}
                $hashes[$asset]=$hash
            }
            $stagedManifest=Get-AiAssetManifest $stage
            if($stagedManifest.Version -cne $manifest.Version){Stop-Ai 'InstallVersionMismatch'}
            Assert-AiRuntimeVersion $stage $manifest.Version
            foreach($asset in $manifest.Assets){if((Get-AiHash ([IO.File]::ReadAllBytes((Join-Path $Source $asset)))) -ne $hashes[$asset]){Stop-Ai 'InstallSourceInvalid'}}
            $r=@{Schema=1;Version=$manifest.Version;Assets=$hashes;PathAdded=$pathAdded;State='Installed'}
            Write-AiInstallJson $C (Join-Path $stage '.ai-switch-install.json') $r
            if((Get-AiTreeHash $C $app) -ne $j.Before){Stop-Ai 'InstallRecoveryConflict'}
            $j.After=Get-AiTreeHash $C $stage;$j.Phase='Promoting';Write-AiInstallJson $C $pending $j
            & $C.Checkpoint 'BeforePromotion'
            if([IO.Directory]::Exists($app)){[IO.Directory]::Move($app,$backup)}
            & $C.Checkpoint 'OldMoved'
            [IO.Directory]::Move($stage,$app)
            & $C.Checkpoint 'NewMoved'
            Restore-AiInstallation $C
        } catch {
            $failure=$_
            try {Restore-AiInstallation $C}catch{
                $errorObject=[InvalidOperationException]::new('InstallRecoveryConflict',$failure.Exception)
                $errorObject.Data['RecoveryType']=$_.Exception.GetType().Name
                $errorObject.Data['CauseSite']=$failure.ScriptStackTrace
                $errorObject.Data['RecoverySite']=$_.ScriptStackTrace
                throw $errorObject
            }
            throw $failure
        }
        $now=[string](& $C.ReadPath)
        if(-not (Test-AiPathEntry $now $app)) {
            if($now -cne $beforePath){Stop-Ai 'InstallPathConflict'}
            $updated=$app;if($now.Length){$updated=$now+';'+$app}
            & $C.WritePath $updated $now
        }
        return @{Status='Installed';Version=$manifest.Version;App=$app}
    } finally {Exit-AiLock $lock}
}

function Test-AiCollectorRuntimeReference($Value,[string]$Runtime) {
    # Inspect only the setting, never execute an edited command or echo its contents.
    if($null -eq $Value){return $false}
    $text=[string]($Value|ConvertTo-Json -Depth 100 -Compress)
    $text=[Environment]::ExpandEnvironmentVariables($text).Replace('\\','\').Replace('/','\')
    if($text.IndexOf($Runtime,[StringComparison]::OrdinalIgnoreCase) -ge 0){return $true}
    # Relative paths, shell variables and short-name paths can obscure the root.
    # A remaining callback filename is ambiguous and requires explicit user repair.
    return $text.IndexOf('claude-collector.ps1',[StringComparison]::OrdinalIgnoreCase) -ge 0
}

function Restore-AiCollectorForUninstall($C,[string]$Runtime) {
    $lock=Enter-AiLock $C
    try {
        $settings=Join-Path $C.Home 'settings.json';$before=Read-AiFile $C $settings;$map=@{}
        if($before.Exists){$map=ConvertFrom-AiJson ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($before.Data)))}
        if($map -isnot [hashtable]){Stop-Ai 'CollectorOwnershipConflict'}
        $key=$null;if($map.ContainsKey('statusLine')){$key=$map.statusLine}
        $receiptPath=Get-AiProtectedPath $C 'collector.owner';Assert-AiPath $C $receiptPath
        if(-not [IO.File]::Exists($receiptPath)) {
            if(Test-AiCollectorRuntimeReference $key $Runtime){Stop-Ai 'CollectorRuntimeReference'}
            return 'No receipt; independent setting preserved'
        }
        $receipt=Read-AiProtected $C 'collector.owner'
        if($receipt.Settings -cne $settings -or $receipt.PreviousPresent -isnot [bool] -or $receipt.Installed -isnot [hashtable]){Stop-Ai 'CollectorOwnershipConflict'}
        if(-not (Test-AiCollectorRuntimeReference $receipt.Installed $Runtime)) {
            if(Test-AiCollectorRuntimeReference $key $Runtime){Stop-Ai 'CollectorRuntimeReference'}
            return 'Other runtime receipt/setting preserved'
        }
        $owned=$key -is [hashtable] -and $key.Count -eq 2 -and $key.type -ceq 'command' -and $key.command -ceq $receipt.Installed.command
        if($owned) {
            if($receipt.PreviousPresent) {
                if(-not $receipt.ContainsKey('Previous') -or (Test-AiCollectorRuntimeReference $receipt.Previous $Runtime)){Stop-Ai 'CollectorOwnershipConflict'}
                $map.statusLine=$receipt.Previous
            } else {$map.Remove('statusLine')}
            $state=@{Exists=$true;Data=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($map|ConvertTo-Json -Depth 100)));Acl=$before.Acl}
            Write-AiFile $C $settings $state $before
        } elseif(Test-AiCollectorRuntimeReference $key $Runtime){Stop-Ai 'CollectorRuntimeReference'}
        [IO.File]::Delete($receiptPath)
        if($owned){return 'Previous statusLine restored'}
        return 'Independent edited statusLine preserved'
    } finally {Exit-AiLock $lock}
}

function Invoke-AiUninstall($C,$Manifest) {
    $app=Join-Path $C.Root 'app';Assert-AiInstallPath $C $app
    $lock=Enter-AiLock @{Provider='installation'}
    try {
        $pending=Join-Path $C.Root 'install.pending.json';Assert-AiInstallPath $C $pending
        if(Test-Path -LiteralPath $pending){Stop-Ai 'InstallRecoveryRequired'}
        $r=Read-AiInstallReceipt $C $Manifest -AllowMissing
        if($null -eq $r){return 'No owned installation; nothing removed'}
        $lines=@(('Runtime: '+$app),('Owned files: '+$r.Assets.Count+' manifest assets + install receipt'),
            ('PATH: '+$app+'; remove one exact installer-added entry only if owned; pre-existing entries remain.'),
            ('Claude user setting: '+(Join-Path $C.Collector.Home 'settings.json')+' -> statusLine (conditional restoration)'),
            ('Collector receipt: '+(Join-Path $C.Collector.Store 'collector.owner')),
            ('Retain accounts/recovery: '+[IO.Path]::GetDirectoryName($C.Collector.Store)+'; retain source/native logins and unrelated files.'))
        foreach($asset in $Manifest.Assets){$lines+=('Remove owned asset: '+(Join-Path $app $asset))}
        $lines+=('Remove install receipt: '+(Join-Path $app '.ai-switch-install.json'))
        $lines|Write-Output
        if(-not (& $C.Confirm $lines)){return 'Cancelled; nothing removed'}
        foreach($asset in $Manifest.Assets) {
            $path=Join-Path $app $asset;Assert-AiInstallPath $C $path
            if([IO.Directory]::Exists($path)){Stop-Ai 'InstallRuntimeModified'}
            if([IO.File]::Exists($path) -and (Get-AiHash ([IO.File]::ReadAllBytes($path))) -ne $r.Assets[$asset]){Stop-Ai 'InstallRuntimeModified'}
        }
        $null=Restore-AiCollectorForUninstall $C.Collector $app
        $r.State='Removing';Write-AiInstallJson $C (Join-Path $app '.ai-switch-install.json') $r
        foreach($asset in $Manifest.Assets) {
            $path=Join-Path $app $asset;Assert-AiInstallPath $C $path
            if([IO.File]::Exists($path)) {
                if((Get-AiHash ([IO.File]::ReadAllBytes($path))) -ne $r.Assets[$asset]){Stop-Ai 'InstallRuntimeModified'}
                [IO.File]::Delete($path)
            }
        }
        if($r.PathAdded) {
            $value=[string](& $C.ReadPath);$parts=New-Object 'Collections.Generic.List[string]'
            foreach($part in $value.Split(';')){$parts.Add($part)}
            for($i=$parts.Count-1;$i -ge 0;$i--){if($parts[$i] -ceq $app){$parts.RemoveAt($i);break}}
            $updated=$parts -join ';'
            if($updated -cne $value){if([string](& $C.ReadPath) -cne $value){Stop-Ai 'InstallPathConflict'};& $C.WritePath $updated $value}
        }
        [IO.File]::Delete((Join-Path $app '.ai-switch-install.json'))
        foreach($dir in @((Join-Path $app 'src'),$app)) {
            Assert-AiInstallPath $C $dir
            if([IO.Directory]::Exists($dir) -and [IO.Directory]::GetFileSystemEntries($dir).Length -eq 0){[IO.Directory]::Delete($dir)}
        }
        return 'Uninstalled; saved accounts, source and independent settings retained'
    } finally {Exit-AiLock $lock}
}

function Install-AiSwitch {
    param([Parameter(Mandatory=$true)][string]$Source,[string]$InstallDirectory='')
    if([string]::IsNullOrWhiteSpace($InstallDirectory)){$InstallDirectory=Read-AiInstallationDirectory}
    $r=Invoke-AiInstall (New-AiInstallationContext $InstallDirectory) $Source
    Write-Output ('Installed ai-switch '+$r.Version+' at '+$r.App+'. Reopen your terminal to reload user PATH.')
}

function Uninstall-AiSwitch {
    param([string]$InstallDirectory='')
    $runtime=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    $manifest=Get-AiAssetManifest $runtime
    if([string]::IsNullOrWhiteSpace($InstallDirectory)) {
        if([IO.File]::Exists((Join-Path $runtime '.ai-switch-install.json'))){$InstallDirectory=[IO.Path]::GetDirectoryName($runtime)}
        else {$InstallDirectory=Read-AiInstallationDirectory}
    }
    Invoke-AiUninstall (New-AiInstallationContext $InstallDirectory) $manifest
}

Export-ModuleMember -Function Install-AiSwitch,Uninstall-AiSwitch,Get-AiInstallationError
