param([string]$Root='dist/m4')
$ErrorActionPreference='Stop'
$r=Get-Content "$Root/final.json" -Raw|ConvertFrom-Json
$old=Import-Csv "$Root/original.csv"
$new=Import-Csv "$Root/derived.csv"
if($old.Count -ne 136 -or ($old|Where-Object CAT -notin '0','Catalog')){throw 'Source verification incomplete'}
if(($old|Where-Object File -eq 'u0413053.cat').SHA256 -ne '5265C87AC645A284849B56F9967BFD1603764718F45A110A292EA1AE8307ED0C'){throw 'Wrong source catalog'}
foreach($f in $new|Where-Object File -notlike 'u0413053.*'){
    if($f.SHA256 -ne ($old|Where-Object File -eq "B412887\$($f.File)").SHA256){throw "Modified payload $($f.File)"}
}
if($r.CI -ne 2 -or $r.VBS -ne 0 -or $r.SecureBoot -ne $false -or $r.Trust.Count -or $r.BootFlags.Count -or $r.BcdChanges.Count -or $r.Extras.Count -or $r.CIWarnings.Count -or $r.SystemWarnings.Count -or $r.SSH -ne 'Running'){throw 'Review security, services and logs'}
$before=Get-Content "$Root/before.log"
$after=Get-Content "$Root/after.log"
if(!($before -match '^DXGI 10de:28e0 .*D3D11=PASS .*D3D12=PASS') -or !($before -match '^VK 10de:28e0 .*Vulkan=PASS')){throw 'Incomplete NVIDIA baseline'}
foreach($id in '1002:164e','10de:28e0'){
    $amd=$id -eq '1002:164e'
    $prefix='PCI\VEN_'+$id.Replace(':','&DEV_')+'&SUBSYS_3C5117AA'
    $device=$r.Devices|Where-Object DeviceID -like "$prefix*"
    $binding=$r.Display|Where-Object DeviceID -like "$prefix*"
    $service=$r.Services|Where-Object Name -eq $device.Service
    if(@($device).Count -ne 1 -or $device.ConfigManagerErrorCode -ne 0 -or $service.State -ne 'Running' -or $service.Signature -ne 'Valid'){throw "Check driver $id"}
    if($amd){
        if($binding.DriverVersion -ne '32.0.11016.14003' -or $service.SHA256 -ne ($old|Where-Object File -like '*amdkmdag.sys').SHA256){throw 'Unexpected AMD version or hash'}
        $event=$r.Events|Where-Object {$_.Id -eq 400 -and $_.Message.Contains($binding.InfName)}|Select-Object -First 1
        if(!$event -or [datetime]$event.TimeCreated -ge [datetime]$r.Boot){throw 'Check restart after installation'}
    }elseif($binding.InfName -ne 'oem2.inf' -or $binding.DriverVersion -ne '32.0.15.6094' -or !$binding.IsSigned){throw 'NVIDIA binding changed'}
    if(!($after -match "^DXGI $id .*flags=0 WDDM=3.2 D3D11=PASS .*compute=4096 D3D12=PASS .*pixels=4096") -or !($after -match "^VK $id .*Vulkan=PASS bytes=16384")){throw "GPU verification failed $id"}
    "$id $($binding.DeviceName) $($binding.InfName) SYS signature valid, WDDM 3.2, D3D11/12 and Vulkan PASS"
}
