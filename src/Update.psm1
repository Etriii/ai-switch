Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'

function Get-AiUpdatePlan([string]$Runtime,[string]$Source='') {
    $runtimePath=[IO.Path]::GetFullPath($Runtime).TrimEnd('\','/')
    $receipt=Join-Path $runtimePath '.ai-switch-install.json'
    if([IO.File]::Exists($receipt)) {
        $kind='Standalone'
        $root=[IO.Path]::GetDirectoryName($runtimePath)
        if([IO.Path]::GetFileName($runtimePath) -ine 'app'){throw 'Unrecognized installation folder; use the retained source installer.'}
    } elseif([IO.Path]::GetFileName($runtimePath) -ieq 'ai-switch' -and
        [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($runtimePath)) -ieq 'node_modules' -and
        [IO.File]::Exists((Join-Path $runtimePath 'bin/ai-switch.cjs'))) {
        $kind='Npm';$root=[IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($runtimePath))
    } else {throw 'Run update using the installed ai-switch command. To refresh a standalone installation from this checkout, use install.ps1.'}
    $sourcePath=''
    if($Source) {
        $sourcePath=[IO.Path]::GetFullPath($Source).TrimEnd('\','/')
        if(-not [IO.File]::Exists((Join-Path $sourcePath 'runtime.psd1')) -or
            -not [IO.File]::Exists((Join-Path $sourcePath 'install.ps1'))) {throw 'Source must be an AI Switch source folder.'}
        if($kind -eq 'Npm') {
            $package=Get-Content -LiteralPath (Join-Path $sourcePath 'package.json') -Raw | ConvertFrom-Json
            if($package.name -cne 'ai-switch' -or $package.bin.'ai-switch' -cne 'bin/ai-switch.cjs'){throw 'Source must contain the ai-switch npm package.'}
        }
    }
    $version=(Import-PowerShellDataFile (Join-Path $runtimePath 'runtime.psd1')).Version
    return @{Kind=$kind;Runtime=$runtimePath;Root=$root;Source=$sourcePath;Version=$version}
}

function Invoke-AiUpdate($Plan,[scriptblock]$Run,[scriptblock]$LatestRelease) {
    if($Plan.Kind -eq 'Npm') {
        $npm=Get-Command npm.cmd -CommandType Application -ErrorAction Stop
        $node=(Get-Command node.exe -CommandType Application -ErrorAction Stop).Source
        $cli=Join-Path ([IO.Path]::GetDirectoryName($npm.Source)) 'node_modules/npm/bin/npm-cli.js'
        if(-not [IO.File]::Exists($cli)){throw 'Cannot locate npm-cli.js beside npm.cmd; reinstall using npm install -g.'}
        # Invoke npm through Node so source paths never pass through cmd.exe.
        $prefix=(@(& $Run $node @($cli,'prefix','--global')) -join "`n").Trim()
        if([IO.Path]::GetFullPath($prefix).TrimEnd('\','/') -ine $Plan.Root) {
            throw 'The active npm global prefix does not own this copy. Use the npm installation that installed AI Switch.'
        }
        $target=$Plan.Source
        if(-not $target) {
            $release=& $LatestRelease
            if($release.tag_name -notmatch '^v\d+\.\d+\.\d+$' -or $release.draft -or $release.prerelease){throw 'Expected a stable versioned GitHub release.'}
            if([version]$release.tag_name.Substring(1) -lt [version]$Plan.Version){throw 'The latest release is older than this installation. Keep this copy until a newer release is published.'}
            $target='github:Etriii/ai-switch#'+$release.tag_name
        }
        & $Run $node @($cli,'install','--global','--ignore-scripts','--install-links','--',$target)
    } else {
        $shell=Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
        if($Plan.Source) {
            $script=Join-Path $Plan.Source 'install.ps1'
        } else {$script=Join-Path $Plan.Runtime 'get-ai-switch.ps1'}
        $arguments=@('-NoProfile','-ExecutionPolicy','Bypass','-File',$script,'-InstallDirectory',$Plan.Root)
        if(-not $Plan.Source){$arguments+=@('-MinimumVersion',$Plan.Version)}
        & $Run $shell $arguments
    }
}

function Update-AiSwitch([string]$Source='') {
    $plan=Get-AiUpdatePlan ([IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))) $Source
    Write-Output ('Updating the '+$plan.Kind+' installation at '+$plan.Runtime)
    Invoke-AiUpdate $plan {
        param($Executable,$Arguments)
        & $Executable @Arguments
        if($LASTEXITCODE -ne 0){throw ('Update command exited with code '+$LASTEXITCODE+'. The update did not complete; retry with the same installation method.')}
    } {
        [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
        Invoke-RestMethod -Uri 'https://api.github.com/repos/Etriii/ai-switch/releases/latest' -Headers @{'User-Agent'='ai-switch-updater';Accept='application/vnd.github+json'}
    }
    Write-Output 'AI Switch updated. Run ai-switch --version to verify. Saved accounts are retained.'
}

Export-ModuleMember -Function Update-AiSwitch
