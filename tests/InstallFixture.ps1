function New-InstallFixture([string]$Root,[string]$Project,[string]$Tests) {
    $fixture=New-FixtureContext (Join-Path $Root 'owner') 'claude'
    $installRoot=Join-Path $Root 'Local App Data/AI Switch'
    $boundaryRoot=[IO.Path]::GetFullPath($Root)
    $boundary={param($Path)
        if(-not [IO.Path]::GetFullPath($Path).StartsWith($boundaryRoot+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'FixtureEscape'}
    }.GetNewClosure()
    $fixture.Store=Join-Path $installRoot 'claude';$fixture.PathBoundary=$boundary
    $fixture.Home=[IO.Path]::GetDirectoryName($fixture.Resources[1].Path)
    $fixture.CollectionCapability={}
    # Cleanup always targets the effective user settings key, represented by a disposable resource.
    $fixture.Resources=@(@{Id='settings';Kind='File';Path=(Join-Path $fixture.Home 'settings.json')})
    $state=@{Path='C:\unrelated;%KEEP_LITERAL%\bin;;C:\Last';Confirmed=$true;Writes=0}
    $c=@{Root=$installRoot;Boundary=$boundary;Copy={param($From,$To) [IO.File]::Copy($From,$To,$false)};
        ReadPath={return $state.Path}.GetNewClosure();WritePath={param($Value,$Expected) if($state.Path -cne $Expected){throw 'InstallPathConflict'};$state.Path=$Value;$state.Writes++}.GetNewClosure();
        Confirm={param($Lines) return $state.Confirmed}.GetNewClosure();Checkpoint={param($Name)};Collector=$fixture;State=$state}
    $source=Join-Path $Root 'Source path with spaces'
    [IO.Directory]::CreateDirectory($source)|Out-Null
    $manifest=Get-AiAssetManifest $Project
    foreach($asset in $manifest.Assets) {
        $target=Join-Path $source $asset;& $boundary $target
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))|Out-Null
        [IO.File]::Copy((Join-Path $Project $asset),$target,$false)
    }
    return @{C=$c;Source=$source;Manifest=$manifest;Native=$fixture}
}

function Invoke-InstallEntrypoint($C,[string]$Entry,[string]$Arguments) {
    $info=New-FixtureProcessInfo $C
    $info.RedirectStandardInput=$true;$info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
    if($Entry.EndsWith('.cmd')) {
        $info.FileName=Join-Path $env:SystemRoot 'System32/cmd.exe'
        $info.Arguments='/d /s /c ""'+$Entry+'" '+$Arguments+'"'
    } else {$info.Arguments='-NoProfile -ExecutionPolicy Bypass -File "'+$Entry+'" '+$Arguments}
    $p=[Diagnostics.Process]::Start($info)
    try {
        $p.StandardInput.Close();$out=$p.StandardOutput.ReadToEndAsync();$err=$p.StandardError.ReadToEndAsync()
        if(-not $p.WaitForExit(12000)){throw 'FixtureChildTimeout'}
        return @{Code=$p.ExitCode;Output=$out.Result;Error=$err.Result}
    } finally {if(-not $p.HasExited){$p.Kill()};$p.Dispose()}
}
