$module=Import-Module (Join-Path $PSScriptRoot '../src/Update.psm1') -Force -PassThru
$count=& $module {
    param($Root,$Project)
    $script:Count=0
    function Check($Condition,[string]$Name){$script:Count++;if(-not $Condition){throw ('Assertion failed: '+$Name)}}
    function Fails([scriptblock]$Action,[string]$Text) {
        $caught=$false;try{& $Action|Out-Null}catch{$caught=$_.Exception.Message.Contains($Text)}
        Check $caught ('Expected update refusal '+$Text)
    }
    Fails {Get-AiUpdatePlan $Project} 'installed ai-switch command'
    $prefix=Join-Path $Root 'npm prefix'
    $runtime=Join-Path $prefix 'node_modules/ai-switch'
    [IO.Directory]::CreateDirectory((Join-Path $runtime 'bin'))|Out-Null
    [IO.File]::WriteAllText((Join-Path $runtime 'bin/ai-switch.cjs'),'fixture')
    [IO.File]::Copy((Join-Path $Project 'runtime.psd1'),(Join-Path $runtime 'runtime.psd1'))
    $plan=Get-AiUpdatePlan $runtime $Project
    Check ($plan.Kind -eq 'Npm' -and $plan.Root -eq $prefix -and $plan.Source -eq $Project) 'npm update selects its current prefix and explicit source'
    Fails {Get-AiUpdatePlan $runtime (Join-Path $Root 'missing')} 'AI Switch source folder'
    $state=@{Calls=@();Prefix=$prefix;ReleaseCalls=0;Release=@{tag_name='v9.0.0';draft=$false;prerelease=$false}}
    $run={param($Executable,$Arguments)
        $state.Calls+=,@{Executable=$Executable;Arguments=$Arguments}
        if($Arguments[1] -eq 'prefix'){return $state.Prefix}
    }.GetNewClosure()
    $latest={$state.ReleaseCalls++;return $state.Release}.GetNewClosure()
    Invoke-AiUpdate $plan $run $latest
    Check ($state.Calls.Count -eq 2 -and $state.ReleaseCalls -eq 0) 'local npm update never fetches a release'
    $a=$state.Calls[1].Arguments
    Check ($a[1] -eq 'install' -and $a[-1] -ceq $Project -and $a -contains '--ignore-scripts' -and $a -contains '--install-links') 'npm update installs a copy with scripts disabled and source as one argument'
    $state.Calls=@();$state.Prefix=Join-Path $Root 'other prefix'
    Fails {Invoke-AiUpdate $plan $run $latest} 'does not own this copy'
    Check ($state.Calls.Count -eq 1 -and $state.ReleaseCalls -eq 0) 'prefix mismatch refuses before install or network'
    $state.Prefix=$prefix;$state.Calls=@();$plan.Source=''
    Invoke-AiUpdate $plan $run $latest
    Check ($state.Calls[1].Arguments[-1] -ceq 'github:Etriii/ai-switch#v9.0.0') 'npm remote update pins the stable release tag'
    foreach($bad in @(@{tag_name='main';draft=$false;prerelease=$false},@{tag_name='v9.0.0';draft=$true;prerelease=$false},@{tag_name='v9.0.0';draft=$false;prerelease=$true})) {
        $state.Release=$bad;$state.Calls=@()
        Fails {Invoke-AiUpdate $plan $run $latest} 'stable versioned'
        Check ($state.Calls.Count -eq 1) 'invalid release never installs'
    }
    $state.Release=@{tag_name='v0.0.1';draft=$false;prerelease=$false}
    Fails {Invoke-AiUpdate $plan $run $latest} 'older than this installation'
    $app=Join-Path $Root 'custom install/app';[IO.Directory]::CreateDirectory($app)|Out-Null
    [IO.File]::WriteAllText((Join-Path $app '.ai-switch-install.json'),'fixture receipt')
    [IO.File]::Copy((Join-Path $Project 'runtime.psd1'),(Join-Path $app 'runtime.psd1'))
    $plan=Get-AiUpdatePlan $app $Project;$state.Calls=@()
    Invoke-AiUpdate $plan $run $latest
    $a=$state.Calls[0].Arguments
    Check ($plan.Kind -eq 'Standalone' -and $a[4] -ceq (Join-Path $Project 'install.ps1') -and $a[-1] -ceq [IO.Path]::GetDirectoryName($app)) 'standalone local update reuses installer and custom destination'
    $plan.Source='';$state.Calls=@()
    Invoke-AiUpdate $plan $run $latest
    $a=$state.Calls[0].Arguments
    Check ($a[4] -ceq (Join-Path $app 'get-ai-switch.ps1') -and $a[-2] -eq '-MinimumVersion' -and $a[-1] -eq $plan.Version) 'standalone remote update uses checksum downloader with downgrade protection'
    Fails {Invoke-AiUpdate $plan {throw 'child failed'} $latest} 'child failed'
    return $script:Count
} $root ([IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')))
$script:Assertions+=$count
$script:CleanupSafe=$true
