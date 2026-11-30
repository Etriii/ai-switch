Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($PSVersionTable.PSVersion.Major -ne 5) {Write-Output 'Windows PowerShell 5.1 required.';exit 2}
$project=Split-Path $PSScriptRoot -Parent
$files=@(Get-ChildItem -LiteralPath "$project/src","$project/tests","$project/tools" -Recurse -File |
    Where-Object Extension -In @('.ps1','.psm1'))+
    @(Get-ChildItem -LiteralPath $project -File | Where-Object Extension -EQ '.ps1')
$count=0
foreach($file in $files) {
    $tokens=$null;$errors=$null
    [Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$tokens,[ref]$errors)|Out-Null
    $count+=@($errors).Count
}
if($count -ne 0) {Write-Output ('FAIL: '+$count+' parse errors.');exit 1}
Import-Module "$project/src/AiSwitch.psm1" -Force
if(@(Get-Command -Module AiSwitch).Count -ne 6){Write-Output 'FAIL: module exports.';exit 1}
Import-PowerShellDataFile "$project/runtime.psd1"|Out-Null
Import-Module "$project/src/Installation.psm1" -Force
if(@(Get-Command -Module Installation).Count -ne 3){Write-Output 'FAIL: installation exports.';exit 1}
$installation=Get-Module Installation
& $installation {param($Source) $null=Get-AiAssetManifest $Source} $project
$assetCount=(Import-PowerShellDataFile "$project/runtime.psd1").Assets.Count
Import-Module "$project/src/Update.psm1" -Force
if(@(Get-Command -Module Update).Count -ne 1){Write-Output 'FAIL: update exports.';exit 1}
Write-Output ('PASS: PowerShell '+$PSVersionTable.PSVersion+'; '+$files.Count+' files parsed; three modules loaded; 6 + 3 + 1 exports; '+$assetCount+'-asset source manifest validated.')
exit 0
