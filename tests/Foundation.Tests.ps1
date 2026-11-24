function Invoke-FixtureEntrypoint($C,[string]$Arguments) {
    $info=New-FixtureProcessInfo $C
    $info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true;$info.RedirectStandardInput=$true
    $entry=[IO.Path]::GetFullPath((Join-Path $Tests '../ai-switch.ps1'))
    $info.Arguments='-NoProfile -ExecutionPolicy Bypass -File "'+$entry+'" '+$Arguments
    $p=[Diagnostics.Process]::Start($info)
    try {
        $output=$p.StandardOutput.ReadToEnd();$errorText=$p.StandardError.ReadToEnd()
        $p.WaitForExit()
        Check (-not ($output+$errorText).Contains($marker)) 'no marker in entrypoint output'
        return @{Code=$p.ExitCode;Output=$output;Error=$errorText}
    } finally {$p.Dispose()}
}
$c=New-FixtureContext (Join-Path $Root 'entrypoint-codex') 'codex'
foreach($case in @(@{Args='--help';Code=0},@{Args='--version';Code=0},@{Args='';Code=2},
    @{Args='codex';Code=2},@{Args='claude';Code=2},@{Args='unknown';Code=2},
    @{Args='--help extra';Code=2},@{Args='"with spaces & metacharacters"';Code=2})) {
    $r=Invoke-FixtureEntrypoint $c $case.Args
    Check ($r.Code -eq $case.Code) 'foundation exact argument validation'
    Check ($r.Error -eq '') 'foundation no raw error stream'
}
Check (-not [IO.Directory]::Exists($c.Store)) 'help and parser never create account store'
Fails {Restore-AiPendingOperation -Provider codex} 'ConfirmationRequired'
Fails {Restore-AiPendingOperation -Provider claude -Confirm} 'NativeClaudeUnverified'
Check ((Get-AiSafeError $marker) -ceq 'OperationFailed') 'unknown provider errors redacted'
