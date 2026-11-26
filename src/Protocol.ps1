# Bounded stdio transport. Never logs provider output; owns only the child it starts.
if (-not ('AiSwitch.Wire' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Threading.Tasks;
namespace AiSwitch {
 public sealed class Wire : IDisposable {
  readonly Process process; readonly Stopwatch clock = Stopwatch.StartNew();
  readonly int timeout; readonly StringBuilder pending = new StringBuilder(); volatile bool stderrOversized;
  readonly char[] buffer = new char[4096]; int received;
  public Wire(ProcessStartInfo info, int milliseconds) {
   timeout=milliseconds; info.UseShellExecute=false; info.CreateNoWindow=true;
   info.RedirectStandardInput=true; info.RedirectStandardOutput=true; info.RedirectStandardError=true;
   process=Process.Start(info);
   Task.Run(() => {try {var b=new char[4096]; int total=0,n;
    while((n=process.StandardError.Read(b,0,b.Length))>0) {total+=n;if(total>1048576) stderrOversized=true;}
   } catch(ObjectDisposedException) {} catch(IOException) {} });
  }
  public void Send(string line) { process.StandardInput.WriteLine(line); process.StandardInput.Flush(); }
  public string Read() {
   while(true) {
    if(stderrOversized) throw new IOException("ProtocolOversized");
    string text=pending.ToString(); int end=text.IndexOf('\n');
    if(end>=0) { pending.Remove(0,end+1); return text.Substring(0,end).TrimEnd('\r'); }
    int left=timeout-(int)clock.ElapsedMilliseconds; if(left<=0) throw new IOException("ProtocolTimeout");
    Task<int> task=process.StandardOutput.ReadAsync(buffer,0,buffer.Length);
    if(!task.Wait(left)) throw new IOException("ProtocolTimeout");
    int n=task.Result; if(n==0) throw new IOException("ProtocolClosed");
    received+=n; if(received>1048576) throw new IOException("ProtocolOversized");
    pending.Append(buffer,0,n);
   }
  }
  public void Dispose() {
   try { process.StandardInput.Close(); if(!process.WaitForExit(500)) {process.Kill();process.WaitForExit(2000);} }
   catch(InvalidOperationException) {} finally {process.Dispose();}
  }
 }
 public static class Input {
  public static string Read(TextReader reader, int max, int timeout) {
   var task=Task.Run(() => {char[] b=new char[max+1];int count=0,n;
    while(count<b.Length && (n=reader.Read(b,count,b.Length-count))>0) count+=n;
    if(count>max) throw new IOException("CollectorOversized");return new String(b,0,count);});
   if(!task.Wait(timeout)) throw new IOException("CollectorTimeout");
   return task.Result;
  }
 }
}
'@
}

function Invoke-AiRpc($Wire,[int]$Id,[string]$Method,$Params) {
    $Wire.Send((@{id=$Id;method=$Method;params=$Params}|ConvertTo-Json -Depth 12 -Compress))
    for($i=0;$i -lt 128;$i++) {
        $r=ConvertFrom-AiJson ($Wire.Read())
        if($r -isnot [hashtable]){Stop-Ai 'ProtocolInvalid'}
        if(-not $r.ContainsKey('id')){continue}
        if(($r.id -isnot [int] -and $r.id -isnot [long]) -or $r.id -ne $Id){Stop-Ai 'ProtocolInvalid'}
        if($r.ContainsKey('error')){Stop-Ai 'UsageQueryFailed'}
        if(-not $r.ContainsKey('result')){Stop-Ai 'ProtocolInvalid'}
        return $r.result
    }
    Stop-Ai 'ProtocolInvalid'
}

function Invoke-AiCodexRead($Info,[int]$Timeout=10000) {
    $wire=$null
    try {
        $wire=[AiSwitch.Wire]::new($Info,$Timeout)
        $null=Invoke-AiRpc $wire 1 'initialize' @{clientInfo=@{name='ai-switch';version='0.2.0'};capabilities=@{experimentalApi=$true}}
        $wire.Send('{"method":"initialized"}')
        $account=Invoke-AiRpc $wire 2 'account/read' @{refreshToken=$false}
        if($null -eq $account.account){Stop-Ai 'SignedOut'}
        $limits=Invoke-AiRpc $wire 3 'account/rateLimits/read' @{}
        # Callers must verify stable identity and isolated backend before persisting any response.
        return @{Account=$account;Limits=$limits}
    } catch {
        $code=$_.Exception.Message
        foreach($safe in @('ProtocolTimeout','ProtocolClosed','ProtocolOversized','ProtocolInvalid','UsageQueryFailed','SignedOut')) {
            if($code.Contains($safe)){Stop-Ai $safe}
        }
        Stop-Ai 'UsageQueryFailed'
    } finally {if($null -ne $wire){$wire.Dispose()}}
}
