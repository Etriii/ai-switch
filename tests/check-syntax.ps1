Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($PSVersionTable.PSVersion.Major -ne 5) {Write-Output 'Windows PowerShell 5.1 required.';exit 2}
$project=Split-Path $PSScriptRoot -Parent
$files=@(Get-ChildItem -LiteralPath "$project/src","$project/tests" -Recurse -File -Include '*.ps1','*.psm1')+
    @(Get-Item -LiteralPath "$project/ai-switch.ps1")
$count=0
foreach($file in $files) {
    $tokens=$null;$errors=$null
    [Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$tokens,[ref]$errors)|Out-Null
    $count+=@($errors).Count
}
if($count -ne 0) {Write-Output ('FAIL: '+$count+' parse errors.');exit 1}
Import-Module "$project/src/AiSwitch.psm1" -Force
if(@(Get-Command -Module AiSwitch).Count -ne 5){Write-Output 'FAIL: module exports.';exit 1}
Write-Output ('PASS: PowerShell '+$PSVersionTable.PSVersion+'; '+$files.Count+' files parsed; module loaded; 5 exports.')
exit 0
