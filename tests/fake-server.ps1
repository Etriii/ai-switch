param([string]$Mode='ok')
$ErrorActionPreference='Stop'
if($Mode -eq 'timeout'){Start-Sleep -Seconds 8;exit}
while($line=[Console]::ReadLine()) {
    $r=$line|ConvertFrom-Json
    if($r.method -eq 'initialized'){continue}
    if($Mode -eq 'closed'){exit}
    if($Mode -eq 'oversized'){[Console]::WriteLine(('x'*1048577));continue}
    if($Mode -eq 'malformed'){[Console]::WriteLine('invalid');continue}
    if($Mode -eq 'id'){[Console]::WriteLine('{"id":9,"result":{}}');continue}
    if($Mode -eq 'stringid'){[Console]::WriteLine('{"id":"1","result":{}}');continue}
    if($Mode -eq 'notifications'){[Console]::WriteLine('{"method":"fixture/notification","params":{"ignored":true}}')}
    $result=@{}
    if($r.method -eq 'account/read') {
        $result=@{account=@{type='chatgpt';email='fixture.invalid'};userId='fixture-user'}
        if($Mode -eq 'signedout'){$result.account=$null}
    }
    if($r.method -eq 'account/rateLimits/read') {
        if($Mode -eq 'error') {
            [Console]::WriteLine((@{id=$r.id;error=@{message='SYNTHETIC-DO-NOT-LOG'}}|ConvertTo-Json -Compress));continue
        }
        $result=@{accountId='fixture-account';rateLimits=@{primary=@{usedPercent=20;windowDurationMins=91;resetsAt=1795568400}}}
    }
    [Console]::WriteLine((@{id=$r.id;result=$result}|ConvertTo-Json -Compress -Depth 10))
}
