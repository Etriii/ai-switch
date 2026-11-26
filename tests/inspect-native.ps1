# Read-only installed protocol inspection; every provider process uses disposable homes.
$ErrorActionPreference='Stop'
$root=Join-Path ([IO.Path]::GetTempPath()) ('ai-switch-test-'+[guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($root)|Out-Null
$passed=$false
try {
    foreach($provider in @('codex','claude')) {
        $binary=(Get-Command ($provider+'.exe') -CommandType Application).Source
        $version=[Diagnostics.FileVersionInfo]::GetVersionInfo($binary).ProductVersion
        Write-Output ($provider+' product version: '+$version+'; executable SHA256: '+(Get-FileHash -Algorithm SHA256 -LiteralPath $binary).Hash.ToLowerInvariant())
    }
    . "$PSScriptRoot/Fixture.ps1"
    $c=New-FixtureContext (Join-Path $root 'probe') 'codex'
    $info=New-FixtureProcessInfo $c
    $info.FileName=(Get-Command codex.exe -CommandType Application).Source
    $info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
    $info.Arguments='--version'
    $p=[Diagnostics.Process]::Start($info)
    $outTask=$p.StandardOutput.ReadToEndAsync();$errTask=$p.StandardError.ReadToEndAsync()
    if(-not $p.WaitForExit(10000)){$p.Kill();throw 'VersionProbeTimeout'}
    $versionText=$outTask.Result;$errTask.Result|Out-Null
    if($p.ExitCode -ne 0 -or $versionText -notmatch '^codex-cli ([0-9.]+)') {throw 'VersionProbeFailed'}
    Write-Output ('Codex disposable version: '+$Matches[1]);$p.Dispose()
    $schema=Join-Path $root 'schema'
    $info.Arguments='app-server generate-json-schema --out "'+$schema+'"'
    $p=[Diagnostics.Process]::Start($info)
    $outTask=$p.StandardOutput.ReadToEndAsync();$errTask=$p.StandardError.ReadToEndAsync()
    if(-not $p.WaitForExit(20000)){$p.Kill();throw 'ProbeTimeout'}
    if($p.ExitCode -ne 0){throw 'SchemaProbeFailed'}
    $outTask.Result|Out-Null;$errTask.Result|Out-Null;$p.Dispose()
    foreach($name in @('GetAccountParams','GetAccountResponse','GetAccountRateLimitsResponse','ConfigReadResponse','ConfigRequirementsReadResponse')) {
        $file=@(Get-ChildItem $schema -Recurse -Filter ($name+'.json'))
        if($file.Count -ne 1){throw 'SchemaMissing'}
        $s=Get-Content -Raw -LiteralPath $file[0].FullName|ConvertFrom-Json
        Write-Output ($name+': '+(($s.properties.PSObject.Properties.Name|Sort-Object)-join ', '))
        if($name -like 'Config*') {
            foreach($d in $s.definitions.PSObject.Properties) {
                if($d.Name -match 'Config$|Requirements|Layer|Source') {
                    Write-Output ($d.Name+': '+(($d.Value.properties.PSObject.Properties.Name|Sort-Object)-join ', '))
                }
            }
        }
    }
    $s=Get-Content -Raw -LiteralPath (Join-Path $schema 'v2/GetAccountRateLimitsResponse.json')|ConvertFrom-Json
    foreach($d in $s.definitions.PSObject.Properties) {
        Write-Output ($d.Name+': '+(($d.Value.properties.PSObject.Properties.Name|Sort-Object)-join ', '))
    }
    # Explicit file storage here belongs only to an empty disposable protocol probe.
    # This is never a runtime fallback or a test against the user's backend.
    $nativeHome=Join-Path $root 'empty-home';[IO.Directory]::CreateDirectory($nativeHome)|Out-Null
    [IO.File]::WriteAllText((Join-Path $nativeHome 'config.toml'),'cli_auth_credentials_store = "file"')
    Import-Module (Join-Path $PSScriptRoot '../src/AiSwitch.psm1') -Force
    $module=Get-Module AiSwitch
    & $module {
        param($NativeHome)
        $si=New-Object Diagnostics.ProcessStartInfo
        $si.FileName=(Get-Command codex.exe).Source;$si.Arguments='app-server';$si.WorkingDirectory=$NativeHome
        foreach($key in @($si.EnvironmentVariables.Keys)) {
            if($key -match 'CODEX|OPENAI|ANTHROPIC|CLAUDE|AZURE|GOOGLE|AWS'){$si.EnvironmentVariables.Remove($key)}
        }
        foreach($key in @('CODEX_HOME','USERPROFILE','HOME','LOCALAPPDATA','APPDATA','PROGRAMDATA')){$si.EnvironmentVariables[$key]=$NativeHome}
        $wire=[AiSwitch.Wire]::new($si,10000)
        try {
            $null=Invoke-AiRpc $wire 1 'initialize' @{clientInfo=@{name='ai-switch-probe';version='0.2.0'};capabilities=@{experimentalApi=$true}}
            $wire.Send('{"method":"initialized"}')
            $configuration=Invoke-AiRpc $wire 10 'config/read' @{includeLayers=$true}
            $requirements=Invoke-AiRpc $wire 11 'configRequirements/read' @{}
            foreach($layer in $configuration.layers) {
                Write-Output ('Disposable configuration layer: '+($layer.name|ConvertTo-Json -Compress)+'; keys: '+(($layer.config.Keys|Sort-Object)-join ','))
            }
            Write-Output ('Disposable requirements: '+($requirements.requirements|ConvertTo-Json -Depth 10 -Compress))
            $account=Invoke-AiRpc $wire 2 'account/read' @{refreshToken=$false}
            if($null -ne $account.account){Stop-Ai 'ProbeIsolationFailed'}
            Write-Output 'PASS installed stdio initialize/initialized/account/read: empty disposable file backend reports signed out.'
            try {$null=Invoke-AiRpc $wire 3 'account/rateLimits/read' @{};Stop-Ai 'ProbeUnexpectedQuota'}
            catch {if($_.Exception.Message -ne 'UsageQueryFailed'){throw}}
            Write-Output 'PASS installed account/rateLimits/read: signed-out error redacted; no authenticated request.'
        } finally {$wire.Dispose()}
    } $nativeHome
    Write-Output 'PASS installed schema/protocol in disposable state only.'
    $passed=$true
} catch {Write-Output 'FAIL native schema probe (diagnostics redacted).';Write-Output ('Disposable evidence retained: '+$root);exit 1}
finally {
    if($passed -and [IO.Path]::GetFullPath($root).StartsWith([IO.Path]::GetTempPath(),[StringComparison]::OrdinalIgnoreCase) -and
       [IO.Path]::GetFileName($root) -match '^ai-switch-test-[a-f0-9]{32}$') {Remove-Item -LiteralPath $root -Recurse -Force}
}
