$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$os=Get-CimInstance Win32_OperatingSystem
$match='^(PCI\\VEN_8086&DEV_125C|ACPI\\ELAN06FA|BTH\\MS_BTHPAN)\\?'
$drivers=Get-CimInstance Win32_PnPSignedDriver
$events=Get-WinEvent -LogName Microsoft-Windows-Kernel-PnP/Configuration -MaxEvents 1500
$devices=foreach($dev in Get-CimInstance Win32_PnPEntity | Where-Object DeviceID -Match $match){
    $id=$dev.DeviceID
    $drv=$drivers|Where-Object DeviceID -eq $id
    $pnp=pnputil /enum-devices /instanceid $id /drivers /services
    if($LASTEXITCODE){throw "Cannot inspect $id"}
    [ordered]@{
        Id=$id; Hardware=$dev.HardwareID; Compatible=$dev.CompatibleID; Code=$dev.ConfigManagerErrorCode
        Service=$dev.Service; Inf=$drv.InfName; Version=$drv.DriverVersion; Signed=$drv.IsSigned; Signer=$drv.Signer
        Pnp=$pnp
        Events=@($events|Where-Object {$_.Properties.Count -and $_.Properties[0].Value -eq $id}|Select-Object -First 3 TimeCreated,Id,Message)
    }
}
$files=foreach($name in 'hidi2c','bthpan'){
    foreach($file in Get-ChildItem "$env:windir\System32\DriverStore\FileRepository\$name.inf_amd64_*\*" -File){
        $sig=Get-AuthenticodeSignature $file.FullName
        [ordered]@{Path=$file.FullName;Hash=(Get-FileHash $file.FullName).Hash;Signature="$($sig.Status)";Type="$($sig.SignatureType)";Signer=$sig.SignerCertificate.Subject}
    }
}
[ordered]@{
    Time=(Get-Date).ToString('o');Boot=$os.LastBootUpTime.ToString('o');OS=$os.Caption;Build=$os.BuildNumber
    SSH=(Get-Service sshd).Status.ToString()
    Network=@(Get-NetAdapter|Select-Object Name,Status,InterfaceDescription,LinkSpeed)
    Counters=@(Get-NetAdapterStatistics|Select-Object Name,ReceivedBytes,SentBytes)
    IPv4=@(Get-NetIPAddress -AddressFamily IPv4|Select-Object InterfaceAlias,IPAddress)
    Dependencies=@($drivers|Where-Object DeviceName -match 'I2C Controller|Bluetooth.*Enumerator|Bluetooth.*Adapter'|Select-Object DeviceName,InfName,DriverVersion,IsSigned)
    Services=@(Get-CimInstance Win32_SystemDriver|Where-Object Name -match '^(BTHPORT|BthPan|hidi2c|amdi2c|NDIS|SpbCx|HidClass)$'|Select-Object Name,State)
    Bluetooth=(Get-Service bthserv -ErrorAction SilentlyContinue).Status.ToString()
    Devices=@($devices);Files=@($files)
} | ConvertTo-Json -Depth 7
