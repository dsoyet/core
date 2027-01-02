param([string]$Directory='dist/m2')
$ErrorActionPreference='Stop'
foreach($i in 2,3){
    $before=Get-Content "$Directory/before-$i.json" -Raw|ConvertFrom-Json
    $after=Get-Content "$Directory/after-$i.json" -Raw|ConvertFrom-Json
    $reboot=$null
    if(Test-Path "$Directory/reboot-$i.json"){$reboot=Get-Content "$Directory/reboot-$i.json" -Raw|ConvertFrom-Json}
    if($after.SSH -ne 'Running' -or "192.168.1.$i" -notin $after.IPv4.IPAddress){throw "Check SSH/network .$i"}
    foreach($d in $before.Devices){
        $now=@($after.Devices|Where-Object Id -eq $d.Id)
        if($now.Count -ne 1){throw "Missing or ambiguous $($d.Id)"}
        $now=$now[0]
        $bound=$now.Code -eq 0 -and $now.Signed -eq $true -and $now.Version -and $now.Service -and $now.Inf
        $persist='Not tested'
        if($reboot -and $reboot.Boot -ne $after.Boot){
            $again=$reboot.Devices|Where-Object Id -eq $d.Id
            $persist=$bound -and $again.Count -eq 1 -and $again.Code -eq 0 -and $again.Signed -eq $true -and $again.Version -eq $now.Version -and $again.Service -eq $now.Service -and $again.Inf -eq $now.Inf
        }
        [pscustomobject]@{HostIP="192.168.1.$i";Id=$d.Id;Before=$d.Code;After=$now.Code;SignedBinding=$bound;PersistentBinding=$persist;Functional='Requires device test'}
    }
}
