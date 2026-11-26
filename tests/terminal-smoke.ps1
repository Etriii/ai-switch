# Actual console + disposable providers only. No fixture flag is exposed by the application.
$ErrorActionPreference='Stop'
if([Console]::IsInputRedirected -or [Console]::IsOutputRedirected){Write-Output 'NOT_RUN terminal smoke: no interactive console.';exit 2}
$root=Join-Path ([IO.Path]::GetTempPath()) ('ai-switch-test-'+[guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($root)|Out-Null
try {
    $module=Import-Module (Join-Path $PSScriptRoot '../src/AiSwitch.psm1') -Force -PassThru
    $result=& $module {
        param($Root,$Tests)
        . (Join-Path $Tests 'Fixture.ps1')
        $c=New-FixtureContext (Join-Path $Root 'terminal') 'claude';$c.Available=$true
        $c.CollectionCapability={Stop-Ai 'ClaudeProvenanceUnverified'}
        Set-FixtureNative $c (New-FixtureSnapshot $c 'one' 'synthetic-terminal')
        $one=Invoke-AiOperation $c 'Save'
        Set-FixtureNative $c (New-FixtureSnapshot $c 'two' 'synthetic-terminal')
        $two=Invoke-AiOperation $c 'Save'
        Set-AiQuota $c $one.Id @(@{Bucket='subscription';Window='five_hour';Minutes=$null;Used=25;Reset='2026-11-25T03:00:00Z'}) 'Claude status line'
        $io=New-AiConsoleIO
        Invoke-AiPicker $io {param($P) return $c}.GetNewClosure() 'claude'
    } $root $PSScriptRoot
    Write-Output ('Terminal smoke completed: exit '+$result+'; only disposable synthetic accounts were used.')
    exit $result
} finally {
    $resolved=[IO.Path]::GetFullPath($root)
    if($resolved.StartsWith([IO.Path]::GetTempPath(),[StringComparison]::OrdinalIgnoreCase) -and
       [IO.Path]::GetFileName($resolved) -match '^ai-switch-test-[a-f0-9]{32}$') {Remove-Item -LiteralPath $resolved -Recurse -Force}
}
