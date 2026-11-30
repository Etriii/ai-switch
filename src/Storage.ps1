function Stop-Ai([string]$Code,[string]$Reason='') {
    $exception=[InvalidOperationException]::new($Code)
    if($Reason){$exception.Data['AiReason']=$Reason}
    throw $exception
}

function ConvertTo-AiMap($Value) {
    if ($null -eq $Value) { return $null }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $map = @{}
        foreach ($p in $Value.PSObject.Properties) { $map[$p.Name] = ConvertTo-AiMap $p.Value }
        return $map
    }
    if ($Value -is [System.Collections.IList]) {
        $items = @(); foreach ($item in $Value) { $items += ,(ConvertTo-AiMap $item) }
        return ,$items
    }
    return $Value
}

function ConvertFrom-AiJson([string]$Text) {
    try { return ConvertTo-AiMap (ConvertFrom-Json -InputObject $Text -ErrorAction Stop) }
    catch { Stop-Ai 'InvalidData' }
}

function Get-AiHash([byte[]]$Bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($Bytes))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Get-AiAclText($Acl) {
    $sddl = $Acl.GetSecurityDescriptorSddlForm([Security.AccessControl.AccessControlSections]'Access, Owner, Group')
    $raw = [Security.AccessControl.RawSecurityDescriptor]::new($sddl)
    # Windows may set this bookkeeping bit during replacement without changing any access rule.
    $raw.SetFlags($raw.ControlFlags -band (-bnot [Security.AccessControl.ControlFlags]::DiscretionaryAclAutoInherited))
    return $raw.GetSddlForm([Security.AccessControl.AccessControlSections]'Access, Owner, Group')
}

function Assert-AiPath($C, [string]$Path) {
    $absolute = [IO.Path]::GetFullPath($Path)
    & $C.PathBoundary $absolute
    $store = [IO.Path]::GetFullPath($C.Store)
    $allowed = $absolute -eq $store -or $absolute.StartsWith($store + '\', [StringComparison]::OrdinalIgnoreCase)
    foreach ($r in $C.Resources) {
        if ($absolute -eq $r.Path -or
            ([IO.Path]::GetDirectoryName($absolute) -eq [IO.Path]::GetDirectoryName($r.Path) -and
             [IO.Path]::GetFileName($absolute) -match '^\.aiswitch-[a-f0-9]{32}\.tmp$')) { $allowed = $true }
    }
    if (-not $allowed) { Stop-Ai 'PathBoundary' }
    $cursor = $absolute
    while ($cursor) {
        if ([IO.File]::Exists($cursor) -or [IO.Directory]::Exists($cursor)) {
            if ([IO.File]::GetAttributes($cursor) -band [IO.FileAttributes]::ReparsePoint) { Stop-Ai 'ReparsePoint' }
        }
        $cursor = [IO.Path]::GetDirectoryName($cursor)
    }
}

function Set-AiPrivateAcl($C, [string]$Path, [switch]$Directory) {
    Assert-AiPath $C $Path
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    if ($Directory) { $acl = New-Object Security.AccessControl.DirectorySecurity }
    else { $acl = New-Object Security.AccessControl.FileSecurity }
    $acl.SetOwner($sid)
    $acl.SetAccessRuleProtection($true, $false)
    $inherit = [Security.AccessControl.InheritanceFlags]::None
    if ($Directory) { $inherit = [Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit' }
    foreach ($identity in @($sid, [Security.Principal.SecurityIdentifier]::new('S-1-5-18'))) {
        $rule = [Security.AccessControl.FileSystemAccessRule]::new($identity, 'FullControl', $inherit, 'None', 'Allow')
        $acl.AddAccessRule($rule)
    }
    if ($Directory) { [IO.Directory]::SetAccessControl($Path, $acl) }
    else { [IO.File]::SetAccessControl($Path, $acl) }
}

function Initialize-AiStore($C) {
    Assert-AiPath $C $C.Store
    if (-not [IO.Directory]::Exists($C.Store)) {
        # The directory is created with its restrictive DACL, before any secret is written.
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $acl = New-Object Security.AccessControl.DirectorySecurity
        $acl.SetOwner($sid); $acl.SetAccessRuleProtection($true, $false)
        foreach ($who in @($sid, [Security.Principal.SecurityIdentifier]::new('S-1-5-18'))) {
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($who,'FullControl','ContainerInherit, ObjectInherit','None','Allow'))
        }
        [IO.Directory]::CreateDirectory($C.Store, $acl) | Out-Null
    }
    Assert-AiPrivateAcl $C $C.Store
}

function Assert-AiPrivateAcl($C, [string]$Path) {
    Assert-AiPath $C $Path
    $acl = Get-Acl -LiteralPath $Path
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if (-not $acl.AreAccessRulesProtected -or $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $sid) { Stop-Ai 'UnsafeAcl' }
    foreach ($rule in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
        if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin @($sid, 'S-1-5-18')) { Stop-Ai 'UnsafeAcl' }
    }
}

function Read-AiFile($C, [string]$Path) {
    Assert-AiPath $C $Path
    if ([IO.Directory]::Exists($Path)) { Stop-Ai 'InvalidResource' }
    if (-not [IO.File]::Exists($Path)) { return @{ Exists=$false; Data=''; Hash='absent'; Acl='' } }
    $bytes = [IO.File]::ReadAllBytes($Path)
    $acl = [IO.File]::GetAccessControl($Path)
    return @{ Exists=$true; Data=[Convert]::ToBase64String($bytes); Hash=(Get-AiHash $bytes);
        Acl=(Get-AiAclText $acl) }
}

function Test-AiSameState($A, $B) {
    return $A.Exists -eq $B.Exists -and $A.Hash -eq $B.Hash -and $A.Acl -eq $B.Acl
}

function Write-AiFile($C, [string]$Path, $State, $Expected, [switch]$Protected) {
    Assert-AiPath $C $Path
    if (-not (Test-AiSameState (Read-AiFile $C $Path) $Expected)) { Stop-Ai 'ExternalConflict' }
    & $C.BeforeWrite $Path
    if (-not (Test-AiSameState (Read-AiFile $C $Path) $Expected)) { Stop-Ai 'ExternalConflict' }
    if (-not $State.Exists) {
        [IO.File]::Delete($Path)
        return
    }
    $parent = [IO.Path]::GetDirectoryName($Path)
    if (-not [IO.Directory]::Exists($parent)) { Stop-Ai 'MissingResourceDirectory' }
    $tmp = Join-Path $parent ('.aiswitch-' + [guid]::NewGuid().ToString('N') + '.tmp')
    Assert-AiPath $C $tmp
    try {
        $acl = New-Object Security.AccessControl.FileSecurity
        if ($State.Acl) { $acl.SetSecurityDescriptorSddlForm($State.Acl) }
        else {
            $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
            $acl.SetOwner($sid); $acl.SetAccessRuleProtection($true, $false)
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid,'FullControl','Allow'))
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new('S-1-5-18'),'FullControl','Allow'))
        }
        $stream = [IO.FileStream]::new($tmp, [IO.FileMode]::CreateNew, [Security.AccessControl.FileSystemRights]::Write,
            [IO.FileShare]::None, 4096, [IO.FileOptions]::WriteThrough, $acl)
        try { $bytes = [Convert]::FromBase64String($State.Data); $stream.Write($bytes,0,$bytes.Length); $stream.Flush($true) }
        finally { $stream.Dispose() }
        if ($Protected) { Assert-AiPrivateAcl $C $tmp }
        if (-not (Test-AiSameState (Read-AiFile $C $Path) $Expected)) { Stop-Ai 'ExternalConflict' }
        if ($Expected.Exists) { [IO.File]::Replace($tmp, $Path, [NullString]::Value) }
        else { [IO.File]::Move($tmp, $Path) }
    } finally { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }
}

function Get-AiProtectedPath($C, [string]$Name) {
    if ($Name -notmatch '^([a-f0-9]{32}\.record|pending\.journal|collector\.owner)$') { Stop-Ai 'InvalidRecordId' }
    return Join-Path $C.Store $Name
}

function Write-AiProtected($C, [string]$Name, $Value) {
    $path = Get-AiProtectedPath $C $Name
    $plain = $null
    try {
        $plain = [Text.Encoding]::UTF8.GetBytes(($Value | ConvertTo-Json -Depth 90 -Compress))
        $cipher = & $C.Protect $plain
        if (-not ($cipher -is [byte[]]) -or $cipher.Length -eq 0) { Stop-Ai 'ProtectionFailed' }
        $state = @{Exists=$true;Data=[Convert]::ToBase64String($cipher);Acl=''}
        Write-AiFile $C $path $state (Read-AiFile $C $path) -Protected
    } catch { Stop-Ai 'ProtectedWriteFailed' }
    finally { if ($plain) { [Array]::Clear($plain,0,$plain.Length) } }
}

function Read-AiProtected($C, [string]$Name) {
    $path = Get-AiProtectedPath $C $Name
    Assert-AiPath $C $path
    if (-not [IO.File]::Exists($path)) { Stop-Ai 'RecordMissing' }
    $plain = $null
    try {
        Assert-AiPrivateAcl $C $path
        $plain = & $C.Unprotect ([IO.File]::ReadAllBytes($path))
        $value = ConvertFrom-AiJson ([Text.Encoding]::UTF8.GetString($plain))
        if ($value.Schema -ne 1 -or $value.Provider -ne $C.Provider -or $value.Backend -ne $C.Backend) { Stop-Ai 'InvalidSchema' }
        return $value
    } catch { Stop-Ai 'ProtectedReadFailed' }
    finally { if ($plain) { [Array]::Clear($plain,0,$plain.Length) } }
}

function Enter-AiLock($C) {
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $security = New-Object Security.AccessControl.MutexSecurity
    $security.SetAccessRuleProtection($true,$false)
    $security.AddAccessRule([Security.AccessControl.MutexAccessRule]::new($sid,'FullControl','Allow'))
    $created = $false
    $mutex = [Threading.Mutex]::new($false, ('Global\AI-Switch-' + $sid.Value + '-' + $C.Provider), [ref]$created, $security)
    $held = $false
    try {
        try { $held = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { Stop-Ai 'ProviderLocked' }
        return $mutex
    } catch { $mutex.Dispose(); throw }
}

function Exit-AiLock($Mutex) { $Mutex.ReleaseMutex(); $Mutex.Dispose() }
