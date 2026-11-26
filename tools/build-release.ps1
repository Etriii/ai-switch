param([string]$Output=(Join-Path $PSScriptRoot '../dist'))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$project=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$outputPath=[IO.Path]::GetFullPath($Output)
$manifest=Import-PowerShellDataFile (Join-Path $project 'runtime.psd1')
Import-Module (Join-Path $project 'src/Installation.psm1') -Force
$module=Get-Module Installation
$null=& $module {param($Source) Get-AiAssetManifest $Source} $project
[IO.Directory]::CreateDirectory($outputPath)|Out-Null
$zip=Join-Path $outputPath ('ai-switch-'+$manifest.Version+'-windows.zip')
if(Test-Path -LiteralPath $zip){throw 'Release archive already exists; choose an empty output directory.'}
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive=[IO.Compression.ZipFile]::Open($zip,[IO.Compression.ZipArchiveMode]::Create)
try {
    foreach($asset in $manifest.Assets) {
        $null=[IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,(Join-Path $project $asset),$asset)
    }
} finally {$archive.Dispose()}
$hash=(Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
$checksum=$zip+'.sha256'
[IO.File]::WriteAllText($checksum,($hash+'  '+[IO.Path]::GetFileName($zip)+"`n"),[Text.UTF8Encoding]::new($false))
Write-Output $zip
Write-Output $checksum
