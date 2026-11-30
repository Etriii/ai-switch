param([string]$Area = 'Core')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($Area -notin @('Core','Codex','PickerUsage','Install','Update','All')) { Write-Output 'Unknown or unimplemented test area.'; exit 2 }
if ($PSVersionTable.PSVersion.Major -ne 5) { Write-Output 'Run with Windows PowerShell 5.1.'; exit 2 }
$root = Join-Path ([IO.Path]::GetTempPath()) ('ai-switch-test-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($root) | Out-Null
$script:Assertions = 0
function Assert($Condition, [string]$Name) {
    $script:Assertions++
    if (-not $Condition) { throw ('Assertion failed: ' + $Name) }
}
function Assert-Fails([scriptblock]$Action, [string]$Code) {
    $caught = $false
    try { & $Action | Out-Null } catch { $caught = $_.Exception.Message -eq $Code }
    Assert $caught ('Expected refusal: ' + $Code)
}
function Assert-FixturePath([string]$Path) {
    $absolute = [IO.Path]::GetFullPath($Path)
    if (-not $absolute.StartsWith($root + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'FixtureEscape' }
    $cursor = $absolute
    while ($cursor -and $cursor.Length -ge $root.Length) {
        if (Test-Path -LiteralPath $cursor) {
            if ((Get-Item -LiteralPath $cursor -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'FixtureEscape' }
        }
        $cursor = [IO.Path]::GetDirectoryName($cursor)
    }
}
try {
    Assert-FixturePath (Join-Path $root 'store')
    Assert-Fails { Assert-FixturePath $env:USERPROFILE } 'FixtureEscape'
    $areas=@($Area);if($Area -eq 'All'){$areas=@('Core','Codex','PickerUsage','Install','Update','Integrated')}
    foreach($part in $areas) {
        $script:CleanupSafe=$false
        $suite = Join-Path $PSScriptRoot ($part+'.Tests.ps1')
        if (-not (Test-Path -LiteralPath $suite)) { throw 'SuiteMissing' }
        $startCount=$script:Assertions
        . $suite
        Write-Output ('PASS '+$part+': '+($script:Assertions-$startCount)+' assertions.')
    }
    Write-Output ('PASS '+$Area+': ' + $script:Assertions + ' assertions; synthetic providers; Windows DPAPI/ACL.')
    exit 0
} catch {
    $script:CleanupSafe=$false
    Write-Output ('FAIL '+$Area+' (diagnostics redacted).')
    if($_.Exception.Message -like 'Assertion failed: *'){Write-Output $_.Exception.Message}
    Write-Output ('Error type: '+$_.Exception.GetType().Name)
    if($_.Exception.InnerException){Write-Output ('Cause type: '+$_.Exception.InnerException.GetType().Name)}
    $cause=$_.Exception
    while($null -ne $cause.InnerException){$cause=$cause.InnerException}
    Write-Output ('Underlying type: '+$cause.GetType().Name+'; HResult '+$cause.HResult)
    foreach($key in @('CauseSite','RecoverySite')){if($_.Exception.Data.Contains($key)){Write-Output $_.Exception.Data[$key]}}
    if(Get-Command Get-AiInstallationError -ErrorAction SilentlyContinue){Write-Output (Get-AiInstallationError $_.Exception.Message)}
    Write-Output $_.ScriptStackTrace
    Write-Output ('Disposable evidence retained: ' + $root)
    exit 1
} finally {
    # Failed runs retain evidence. Successful suites explicitly mark cleanup safe.
    if (Get-Variable CleanupSafe -Scope Script -ErrorAction SilentlyContinue) {
        if ($script:CleanupSafe) {
            $resolved = [IO.Path]::GetFullPath($root)
            if ($resolved.StartsWith([IO.Path]::GetTempPath(), [StringComparison]::OrdinalIgnoreCase) -and
                [IO.Path]::GetFileName($resolved) -match '^ai-switch-test-[a-f0-9]{32}$') {
                Remove-Item -LiteralPath $resolved -Recurse -Force
            }
        }
    }
}
