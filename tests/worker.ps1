param([Parameter(Mandatory=$true)][string]$Root,
    [ValidateSet('codex','claude')][string]$Provider,
    [ValidateSet('Lock','Interrupt')][string]$Mode,
    [string]$Checkpoint='Prepared',[string]$Target='')
$ErrorActionPreference='Stop'
Import-Module "$PSScriptRoot/../src/AiSwitch.psm1" -Force
$m=Get-Module AiSwitch
& $m {
    param($Root,$Provider,$Mode,$Checkpoint,$Target,$Tests)
    . "$Tests/Fixture.ps1"
    $c=New-FixtureContext $Root $Provider
    $signal=Join-Path $Root 'ready.signal'
    & $c.PathBoundary $signal
    if($Mode -eq 'Lock') {
        $lock=Enter-AiLock $c
        try {
            [IO.File]::WriteAllText($signal,'ready')
            $limit=[DateTime]::UtcNow.AddSeconds(30)
            $release=Join-Path $Root 'release.signal'; & $c.PathBoundary $release
            while(-not [IO.File]::Exists($release) -and [DateTime]::UtcNow -lt $limit) { Start-Sleep -Milliseconds 20 }
        } finally {Exit-AiLock $lock}
    } else {
        $c.Checkpoint={param($Name)
            if($Name -eq $Checkpoint) {
                [IO.File]::WriteAllText($signal,'ready')
                # Parent terminates only this disposable child to prove abrupt process loss.
                Start-Sleep -Seconds 30
                throw 'FixtureInterruptionTimeout'
            }
        }.GetNewClosure()
        Invoke-AiOperation $c 'Activate' $Target | Out-Null
    }
} $Root $Provider $Mode $Checkpoint $Target $PSScriptRoot
