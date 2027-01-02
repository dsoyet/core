$ErrorActionPreference='Stop'
$manifest=Import-Csv evidence/m2/files.csv
foreach($node in 2,3){
    $r=Get-Content "dist/m3/final-$node.json" -Raw|ConvertFrom-Json
    if($r.Trust.Count -or $r.BootOptions.Count -or $r.BcdChanges.Count -or $r.SecureBoot -ne $false -or $r.VBS -ne 0 -or $r.CI -ne 2 -or $r.RecentErrors.Count -or !($r.WinRE -match 'Enabled')){throw "Review security status on .$node"}
    if($r.SSH -ne 'Running' -or "192.168.1.$node" -notin $r.IP.IPAddress -or ($r.Devices|Where-Object ConfigManagerErrorCode -ne 0)){throw "Review PnP/network on .$node"}
    $names=if($node -eq 2){'bthpan','e2fn'}else{'hidi2c','bthpan'}
    foreach($name in $names){
        $service=if($name -eq 'e2fn'){'e2fnexpress'}else{$name}
        $d=@($r.Devices|Where-Object Service -eq $service)
        $driver=@($r.Drivers|Where-Object Name -eq $service)
        if($d.Count -ne 1 -or $driver.Count -ne 1 -or $driver[0].State -ne 'Running' -or $driver[0].Signature -ne 'Valid'){throw "Check $service on .$node"}
        if($driver[0].Hash -notin ($manifest|Where-Object File -eq "$name.sys").SHA256){throw "Unexpected SYS for $service"}
        $bound=$r.Bindings|Where-Object DeviceID -eq $d[0].DeviceID
        $log=Get-ChildItem "dist/m3/$name/node-$node-*.log"|Sort-Object Name -Descending|Select-Object -First 1
        $lines=Get-Content $log.FullName
        if(!$bound.InfName -or !($lines -match "^Published Name:\s+$($bound.InfName)$") -or !($lines -match '^Exit=(0|3010)$')){throw "Binding mismatch on .$node"}
        if([datetime]$lines[0] -eq [datetime]$r.Boot){throw "Reboot pending on .$node"}
        if(!($r.Events|Where-Object {$_.Id -eq 410 -and $_.Message -match [regex]::Escape($d[0].DeviceID)})){throw "Check start event for $service"}
        [pscustomobject]@{HostIP="192.168.1.$node";Driver=$name;Inf=$bound.InfName;Version=$bound.DriverVersion;PackageTrusted=$bound.IsSigned;SysSignature=$driver[0].Signature;StartedAfterRestart=$true}
    }
}
