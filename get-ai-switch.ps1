param(
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*$')][string]$Repository='Etriii/ai-switch',
    [ValidatePattern('^(latest|v\d+\.\d+\.\d+)$')][string]$Version='latest',
    [string]$InstallDirectory='',
    [ValidatePattern('^\d+\.\d+\.\d+$')][string]$MinimumVersion='0.0.0'
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($PSVersionTable.PSVersion.Major -ne 5){throw 'Use Windows PowerShell 5.1.'}
[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
$release='https://api.github.com/repos/'+$Repository+'/releases/'
if($Version -eq 'latest'){$release+='latest'}else{$release+='tags/'+$Version}
$metadata=Invoke-RestMethod -Uri $release -Headers @{'User-Agent'='ai-switch-installer';Accept='application/vnd.github+json'}
if($metadata.tag_name -notmatch '^v(\d+\.\d+\.\d+)$' -or $metadata.draft -or $metadata.prerelease){throw 'Expected a stable versioned release.'}
$number=$Matches[1]
if([version]$number -lt [version]$MinimumVersion){throw 'The latest release is older than this installation. Keep this copy until a newer release is published.'}
$name='ai-switch-'+$number+'-windows.zip'
$base='https://github.com/'+$Repository+'/releases/download/'+$metadata.tag_name+'/'
$root=Join-Path ([IO.Path]::GetTempPath()) ('ai-switch-download-'+[guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($root)|Out-Null
try {
    $zip=Join-Path $root $name;$sum=$zip+'.sha256'
    Invoke-WebRequest -UseBasicParsing -Uri ($base+$name) -OutFile $zip
    Invoke-WebRequest -UseBasicParsing -Uri ($base+$name+'.sha256') -OutFile $sum
    $expected=[IO.File]::ReadAllText($sum).Trim()
    if($expected -cnotmatch ('^([a-f0-9]{64})  '+[regex]::Escape($name)+'$')){throw 'Invalid release checksum format.'}
    $hash=$Matches[1]
    if((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant() -cne $hash){throw 'Release checksum mismatch.'}
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive=[IO.Compression.ZipFile]::OpenRead($zip)
    $destination=Join-Path $root 'runtime';[IO.Directory]::CreateDirectory($destination)|Out-Null
    try {
        $seen=@{};$total=0L
        foreach($entry in $archive.Entries) {
            if($entry.FullName -notmatch '^(src/)?[a-zA-Z][a-zA-Z0-9.-]*\.(ps1|psm1|psd1|cmd|md)$' -or $seen.ContainsKey($entry.FullName)){throw 'Unexpected release archive entry.'}
            $total+=$entry.Length;if($total -gt 16777216){throw 'Release archive is too large.'}
            $seen[$entry.FullName]=$true
            $target=Join-Path $destination $entry.FullName
            [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))|Out-Null
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,$target,$false)
        }
    } finally {$archive.Dispose()}
    $manifest=Import-PowerShellDataFile (Join-Path $destination 'runtime.psd1')
    if($manifest.Version -cne $number -or $seen.Count -ne $manifest.Assets.Count){throw 'Release manifest mismatch.'}
    foreach($asset in $manifest.Assets){if(-not $seen.ContainsKey($asset)){throw 'Release asset missing.'}}
    $installArguments=@('-NoProfile','-ExecutionPolicy','Bypass','-File',(Join-Path $destination 'install.ps1'))
    if($InstallDirectory){$installArguments+=@('-InstallDirectory',$InstallDirectory)}
    & (Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe') @installArguments
    if($LASTEXITCODE -ne 0){throw 'Installation failed; downloaded recovery source is retained.'}
    Write-Output ('Installed ai-switch '+$number+'. Reopen your terminal. Recovery source: '+$destination)
} catch {
    Write-Output ('Download/recovery files retained: '+$root)
    throw
}
