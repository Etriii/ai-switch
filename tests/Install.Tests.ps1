$module=Import-Module (Join-Path $PSScriptRoot '../src/Installation.psm1') -Force -PassThru
$count=& $module {
    param($Root,$Tests,$Project)
    . (Join-Path $Tests 'Fixture.ps1')
    . (Join-Path $Tests 'InstallFixture.ps1')
    $script:Count=0
    function Check($Condition,[string]$Name){$script:Count++;if(-not $Condition){throw ('Assertion failed: '+$Name)}}
    function Fails([scriptblock]$Action,[string]$Code) {
        $caught=$false;try{& $Action|Out-Null}catch{$caught=$_.Exception.Message -eq $Code}
        Check $caught ('Expected refusal '+$Code)
    }
    $f=New-InstallFixture (Join-Path $Root 'install') $Project $Tests;$c=$f.C;$source=$f.Source;$m=$f.Manifest
    $chosen=Join-Path (Join-Path $Root 'install') 'Chosen programs/AI Switch'
    $selected=Read-AiInstallationDirectory {param($Prompt) return $chosen}.GetNewClosure()
    Check ($selected -ceq [IO.Path]::GetFullPath($chosen)) 'prompt accepts a custom installation folder with spaces'
    Check (-not [IO.Directory]::Exists($selected)) 'folder selection itself makes no filesystem changes'
    $c.Root=$selected
    Check ((Read-AiInstallationDirectory {param($Prompt) return ''}) -ceq (Get-AiDefaultInstallationDirectory)) 'blank input accepts the default folder'
    $answers=New-Object 'Collections.Generic.Queue[string]';$answers.Enqueue('relative-folder');$answers.Enqueue($chosen)
    Check ((Read-AiInstallationDirectory {param($Prompt) return $answers.Dequeue()}.GetNewClosure()) -ceq $selected) 'invalid input is rejected and prompted again'
    foreach($bad in @('relative-folder','C:relative','C:\','\\server\share\app','C:\bad;entry','C:\bad"entry','C:\bad*entry','C:\bad:entry','C:\nul\app',(Join-Path $source 'README.md'))) {
        Fails {ConvertTo-AiInstallationDirectory $bad} 'InstallDirectoryInvalid'
    }
    Check ((ConvertTo-AiInstallationDirectory ('"'+$chosen+'"')) -ceq $selected) 'quoted folder input is supported'
    Check ((ConvertTo-AiInstallationDirectory '%TEMP%\AI Switch') -ceq ([IO.Path]::GetFullPath((Join-Path $env:TEMP 'AI Switch')))) 'environment-variable references are expanded'
    $headless=Invoke-InstallEntrypoint $f.Native (Join-Path $source 'install.ps1') ''
    Check ($headless.Code -eq 1 -and $headless.Output.Contains('-InstallDirectory')) 'headless installation requires an explicit destination'
    $invalid=Invoke-InstallEntrypoint $f.Native (Join-Path $source 'install.ps1') '-InstallDirectory relative-folder'
    Check ($invalid.Code -eq 1 -and $invalid.Output.Contains('absolute local folder')) 'entrypoint refuses an invalid explicit destination'
    $accountStore=$c.Collector.Store
    $app=Join-Path $c.Root 'app';$pathBefore=$c.State.Path
    $sentinel=Join-Path ([IO.Path]::GetDirectoryName($accountStore)) 'codex/retained.record';[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($sentinel))|Out-Null
    [IO.File]::WriteAllText($sentinel,'opaque-retained-data')
    $sourceBefore=@{};foreach($a in $m.Assets){$sourceBefore[$a]=Get-AiHash ([IO.File]::ReadAllBytes((Join-Path $source $a)))}
    $r=Invoke-AiInstall $c $source
    Check ($r.Status -eq 'Installed' -and [IO.Directory]::Exists($app)) 'install succeeds in spaces'
    Check ($c.Collector.Store -ceq $accountStore) 'custom runtime location preserves the existing saved-account store'
    $installedModule=Import-Module (Join-Path $app 'src/Installation.psm1') -PassThru
    try {Check ((& $installedModule {Get-AiDefaultInstallationDirectory}) -ceq $c.Root) 'installed installer and uninstaller discover their custom root'}
    finally {Remove-Module -ModuleInfo $installedModule -Force}
    Check ($c.State.Path -ceq ($pathBefore+';'+$app)) 'append only exact owned PATH segment; preserve literals and empty segments'
    Check (-not [IO.Directory]::Exists((Join-Path $app 'tests')) -and -not [IO.Directory]::Exists((Join-Path $app '.implementation-plans'))) 'runtime manifest excludes test/planning trees'
    Check ((Read-AiInstallReceipt $c $m).Assets.Count -eq $m.Assets.Count) 'receipt has explicit runtime assets only'
    $extra=Join-Path $app 'unrelated.txt';[IO.File]::WriteAllText($extra,'user-file')
    $null=Invoke-AiInstall $c $source
    Check ($c.State.Writes -eq 1 -and $c.State.Path -ceq ($pathBefore+';'+$app)) 'install twice has no duplicate PATH write'
    Check ([IO.File]::ReadAllText($extra) -ceq 'user-file') 'repeat install retains unrelated runtime file'
    [IO.File]::AppendAllText((Join-Path $source 'README.md'),"`nFixture refresh revision.`n")
    $null=Invoke-AiInstall $c $source
    Check ([IO.File]::ReadAllText((Join-Path $app 'README.md')).Contains('Fixture refresh revision.')) 'reinstall refreshes source assets'
    $legacy=Read-AiInstallReceipt $c $m
    $legacy.Version='0.1.0'
    foreach($asset in @('get-ai-switch.ps1','src/Update.psm1')) {
        $legacy.Assets.Remove($asset)
        [IO.File]::Delete((Join-Path $app $asset))
    }
    Write-AiInstallJson $c (Join-Path $app '.ai-switch-install.json') $legacy
    $collision=Join-Path $app 'get-ai-switch.ps1'
    [IO.File]::WriteAllText($collision,'unowned file')
    Fails {Invoke-AiInstall $c $source} 'InstallConflict'
    Check ([IO.File]::ReadAllText($collision) -ceq 'unowned file') 'upgrade retains an unowned new asset collision'
    [IO.File]::Delete($collision)
    $null=Invoke-AiInstall $c $source
    Check ((Read-AiInstallReceipt $c $m).Version -eq $m.Version -and [IO.File]::Exists($collision)) 'original runtime upgrades to the new asset manifest'
    Check ([IO.File]::Exists($sentinel) -and [IO.File]::ReadAllText($extra) -ceq 'user-file' -and $c.State.Writes -eq 1) 'upgrade retains saved accounts, unrelated files and PATH ownership'
    $before=Get-AiTreeHash $c $app;$copyState=@{N=0}
    $c.Copy={param($From,$To) $copyState.N++;if($copyState.N -eq 5){throw 'CopyFailure'};[IO.File]::Copy($From,$To,$false)}.GetNewClosure()
    Fails {Invoke-AiInstall $c $source} 'CopyFailure'
    Check ((Get-AiTreeHash $c $app) -ceq $before) 'mid-copy failure preserves whole installed tree'
    Check (-not [IO.File]::Exists((Join-Path $c.Root 'install.pending.json'))) 'copy failure cleans owned staging/journal'
    $c.Copy={param($From,$To) [IO.File]::Copy($From,$To,$false)}
    foreach($checkpoint in @('BeforePromotion','OldMoved','NewMoved')) {
        $c.Checkpoint={param($Name) if($Name -eq $checkpoint){throw 'PromotionInterruption'}}.GetNewClosure()
        Fails {Invoke-AiInstall $c $source} 'PromotionInterruption'
        Check ((Get-AiTreeHash $c $app) -ceq $before) 'promotion interruption recovers coherent runtime'
        Check (-not [IO.File]::Exists((Join-Path $c.Root 'install.pending.json'))) 'interrupted directory promotion resolved'
    }
    $c.Checkpoint={param($Name)}
    foreach($arg in @('--help','--version')) {
        $s=Invoke-InstallEntrypoint $f.Native (Join-Path $source 'ai-switch.ps1') $arg
        foreach($entry in @('ai-switch.ps1','ai-switch.cmd')) {
            $i=Invoke-InstallEntrypoint $f.Native (Join-Path $app $entry) $arg
            Check ($i.Code -eq 0 -and $s.Code -eq 0 -and $i.Output -ceq $s.Output -and $i.Error -eq '') 'installed launcher/source help-version parity in spaces'
        }
    }
    $bad=Join-Path $source 'ai-switch.ps1';$original=[IO.File]::ReadAllText($bad)
    [IO.File]::WriteAllText($bad,"Write-Output 'ai-switch 9.9.9'`nexit 0`n")
    Fails {Invoke-AiInstall $c $source} 'InstallVersionMismatch'
    Check ((Get-AiTreeHash $c $app) -ceq $before) 'source version mismatch preserves installed runtime'
    [IO.File]::WriteAllText($bad,$original)
    $missing=Join-Path $source 'src/Usage.ps1';$missingText=[IO.File]::ReadAllText($missing);[IO.File]::Delete($missing)
    Fails {Invoke-AiInstall $c $source} 'InstallSourceInvalid'
    [IO.File]::WriteAllText($missing,$missingText)
    $c.State.Confirmed=$false
    $null=Invoke-AiUninstall $c $m
    Check ((Get-AiTreeHash $c $app) -ceq $before -and $c.State.Path -ceq ($pathBefore+';'+$app)) 'uninstall cancellation preserves runtime and PATH'
    $c.State.Confirmed=$true
    [IO.File]::AppendAllText((Join-Path $app 'README.md'),'user runtime edit')
    Fails {Invoke-AiUninstall $c $m} 'InstallRuntimeModified'
    $null=Invoke-AiInstall $c $source
    $c.State.Path+=';C:\later-user-path'
    $null=Invoke-AiUninstall $c $m
    Check ($c.State.Path -ceq ($pathBefore+';C:\later-user-path')) 'uninstall removes exact owned entry preserving later edits'
    Check ([IO.File]::Exists($extra) -and [IO.File]::Exists($sentinel)) 'uninstall retains unrelated installed files and account data'
    foreach($a in $m.Assets){Check (-not [IO.File]::Exists((Join-Path $app $a))) 'uninstall deletes only explicit runtime asset';Check ([IO.File]::Exists((Join-Path $source $a))) 'source retained'}
    Check ((Invoke-AiUninstall $c $m) -eq 'No owned installation; nothing removed') 'repeat uninstall no-op'
    foreach($a in $m.Assets){if($a -ne 'README.md'){Check ((Get-AiHash ([IO.File]::ReadAllBytes((Join-Path $source $a)))) -ceq $sourceBefore[$a]) 'source bytes unchanged by lifecycle'}}
    $f=New-InstallFixture (Join-Path $Root 'preexisting') $Project $Tests;$c=$f.C;$app=Join-Path $c.Root 'app'
    $c.State.Path='C:\first;'+$app+';C:\last';$pre=$c.State.Path
    $null=Invoke-AiInstall $c $f.Source
    Check (-not (Read-AiInstallReceipt $c $m).PathAdded) 'preexisting PATH entry never claimed'
    $null=Invoke-AiUninstall $c $m
    Check ($c.State.Path -ceq $pre) 'preexisting PATH remains after uninstall'
    # Conditional settings cleanup uses genuine DPAPI receipts but never a native collection capability.
    foreach($case in @('absent','existing','unrelated','independent','modified','failed','corrupt','noreceipt')) {
        $f=New-InstallFixture (Join-Path $Root ('collector-'+$case)) $Project $Tests;$c=$f.C;$cc=$c.Collector
        $app=Join-Path $c.Root 'app';$null=Invoke-AiInstall $c $f.Source
        $settings=Join-Path $cc.Home 'settings.json';$command='powershell.exe -File "'+(Join-Path $app 'src/claude-collector.ps1')+'"'
        $previous=@{type='command';command='independent previous command'}
        Initialize-AiStore $cc
        $receipt=@{Schema=1;Provider='claude';Backend=$cc.Backend;Settings=$settings;PreviousPresent=($case -eq 'existing');Previous=$previous;Installed=@{type='command';command=$command};Phase='Installed'}
        Write-AiProtected $cc 'collector.owner' $receipt
        $map=@{theme='dark';statusLine=$receipt.Installed}
        if($case -eq 'unrelated'){$map.font=17}
        if($case -eq 'independent'){$map.statusLine=@{type='command';command='later independent command'}}
        if($case -eq 'modified'){$map.statusLine.command=$command+' --user-edit'}
        if($case -eq 'noreceipt'){[IO.File]::Delete((Get-AiProtectedPath $cc 'collector.owner'))}
        if($case -eq 'corrupt'){[IO.File]::WriteAllBytes((Get-AiProtectedPath $cc 'collector.owner'),[byte[]](1,2,3))}
        [IO.File]::WriteAllText($settings,($map|ConvertTo-Json -Depth 15))
        $settingsHash=(Read-AiFile $cc $settings).Hash
        if($case -eq 'failed'){$cc.BeforeWrite={param($Path) throw 'RestoreDenied'}}
        if($case -in @('modified','noreceipt','failed','corrupt')) {
            $code='CollectorRuntimeReference';if($case -eq 'failed'){$code='RestoreDenied'};if($case -eq 'corrupt'){$code='ProtectedReadFailed'}
            Fails {Invoke-AiUninstall $c $m} $code
            Check ([IO.File]::Exists((Join-Path $app 'ai-switch.cmd')) -and (Read-AiFile $cc $settings).Hash -ceq $settingsHash) 'cleanup refusal preserves runtime and setting'
            continue
        }
        $null=Invoke-AiUninstall $c $m
        $after=ConvertFrom-AiJson ([IO.File]::ReadAllText($settings))
        Check ($after.theme -eq 'dark') 'uninstall retains unrelated setting'
        if($case -eq 'existing'){Check ($after.statusLine.command -ceq $previous.command) 'previous existing key restored'}
        elseif($case -eq 'independent'){Check ($after.statusLine.command -ceq 'later independent command') 'independent replacement preserved'}
        else {Check (-not $after.ContainsKey('statusLine')) 'previous absent key restored'}
        if($case -eq 'unrelated'){Check ($after.font -eq 17) 'later unrelated settings edit survives restore'}
        Check (-not [IO.File]::Exists((Get-AiProtectedPath $cc 'collector.owner'))) 'resolved collector receipt removed'
    }
    return $script:Count
} $root $PSScriptRoot ([IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')))
$script:Assertions+=$count
$script:CleanupSafe=$true
