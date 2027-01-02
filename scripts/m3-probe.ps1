$ProgressPreference='SilentlyContinue'
$ErrorActionPreference='Stop'
$os=Get-CimInstance Win32_OperatingSystem
$dg=Get-CimInstance -Namespace root/Microsoft/Windows/DeviceGuard Win32_DeviceGuard
$rx='ELAN06FA|MS_BTHPAN|VEN_8086&DEV_125C'
$bindings=Get-CimInstance Win32_PnPSignedDriver|Where-Object DeviceID -match $rx
$events=Get-WinEvent -LogName 'Microsoft-Windows-Kernel-PnP/Configuration' -MaxEvents 1500 -ErrorAction SilentlyContinue
$sys=foreach($name in 'hidi2c','bthpan','e2fnexpress'){
    $drv=Get-CimInstance Win32_SystemDriver -Filter "Name='$name'"
    if(!$drv){continue}
    $file=$drv.PathName -replace '^\\SystemRoot',$env:windir -replace '^\\\?\?\\',''
    if(Test-Path -LiteralPath $file){
        $sig=Get-AuthenticodeSignature -LiteralPath $file
        [ordered]@{Name=$name;State=$drv.State;Path=$file;Hash=(Get-FileHash -LiteralPath $file).Hash;Signature="$($sig.Status)";Signer=$sig.SignerCertificate.Subject}
    }else{[ordered]@{Name=$name;State=$drv.State;Path=$file}}
}
[ordered]@{
    Boot=$os.LastBootUpTime.ToString('o')
    SecureBoot=Confirm-SecureBootUEFI
    VBS=$dg.VirtualizationBasedSecurityStatus
    CI=$dg.CodeIntegrityPolicyEnforcementStatus
    BCD=@(bcdedit /enum '{current}')
    BcdChanges=@(foreach($name in 'hidi2c','bthpan','e2fn'){
        $baseline="$env:USERPROFILE\corelab-$name\bcd-before.txt"
        if(Test-Path $baseline){Compare-Object (Get-Content $baseline) (bcdedit /enum '{current}')}
    })
    Speeds=@(Get-NetAdapter|Where-Object InterfaceDescription -match 'I226'|ForEach-Object {
        (Get-NetAdapterAdvancedProperty -Name $_.Name -RegistryKeyword '*SpeedDuplex').ValidDisplayValues
    })
    BootOptions=@(bcdedit /enum all | Where-Object {$_ -match 'testsigning|nointegritychecks|debug\s+Yes|flightsigning'})
    WinRE=@(reagentc /info | Where-Object {$_ -match 'Windows RE status'})
    RecentErrors=@(Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-CodeIntegrity/Operational';StartTime=$os.LastBootUpTime;Level=1,2,3} -MaxEvents 300 -ErrorAction SilentlyContinue|Where-Object Message -match 'e2fn|hidi2c|bthpan'|Select-Object Id,Message)
    NapServices=@(Get-PnpDevice -PresentOnly |Where-Object InstanceId -match '^BTHENUM\\\{00001116').Count
    Media=@(Get-NetAdapter|Where-Object InterfaceDescription -match 'I226|Personal Area'|Select-Object Name,MediaConnectionState,DriverVersion,ReceiveLinkSpeed,TransmitLinkSpeed)
    Stats=@(Get-NetAdapter|Where-Object InterfaceDescription -match 'I226|Personal Area'|Get-NetAdapterStatistics -ErrorAction SilentlyContinue|Select-Object Name,ReceivedBytes,SentBytes)
    Trust=@(Get-ChildItem Cert:\LocalMachine\Root,Cert:\LocalMachine\TrustedPublisher|Where-Object Subject -like 'CN=Core M3*'|Select-Object Thumbprint)
    Devices=@(Get-CimInstance Win32_PnPEntity|Where-Object {$_.DeviceID -match $rx -or $_.ConfigManagerErrorCode -ne 0}|Select-Object Name,DeviceID,ConfigManagerErrorCode,Service)
    Bindings=@($bindings|Select-Object DeviceID,InfName,DriverVersion,IsSigned,Signer)
    Drivers=@($sys)
    Network=@(Get-NetAdapter -IncludeHidden|Where-Object {$_.Status -eq 'Up' -or $_.InterfaceDescription -match 'I226|Personal Area'}|Select-Object Name,Status,LinkSpeed,InterfaceDescription,ifIndex)
    IP=@(Get-NetIPAddress -AddressFamily IPv4|Select-Object InterfaceAlias,IPAddress)
    Events=@($events|Where-Object Message -match $rx|Select-Object -First 20 RecordId,TimeCreated,Id,Message)
    SSH=(Get-Service sshd).Status.ToString()
}|ConvertTo-Json -Depth 6
