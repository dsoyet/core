$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
Set-Location $PSScriptRoot -ErrorAction Stop
$os=Get-CimInstance Win32_OperatingSystem
$dg=Get-CimInstance -Namespace root/Microsoft/Windows/DeviceGuard Win32_DeviceGuard
$fw=Get-CimInstance -Namespace root/wmi -ClassName LENOVO_GAMEZONE_DATA
$methods=$fw.CimClass.CimClassMethods.Name
$mode=foreach($m in 'GetIGPUModeStatus','GetGSyncStatus','GetGSync'){
    if($m -in $methods){$value=Invoke-CimMethod -InputObject $fw -MethodName $m;[ordered]@{Method=$m;Data=$value.Data;ReturnValue=$value.ReturnValue}}
}
$drivers=foreach($d in Get-CimInstance Win32_SystemDriver|Where-Object Name -in 'nvlddmkm','amduw23g'){
    $file=$d.PathName -replace '^\\SystemRoot',$env:windir -replace '^\\\?\?\\',''
    $sig=Get-AuthenticodeSignature -LiteralPath $file
    [ordered]@{Name=$d.Name;State=$d.State;File=$file;SHA256=(Get-FileHash $file).Hash;Signature="$($sig.Status)";Signer=$sig.SignerCertificate.Subject}
}
pnputil /enum-devices /class Display /deviceids /drivers /services|Set-Content after.txt
$r=[ordered]@{
    BootFlags=@(bcdedit /enum all | Where-Object {$_ -match 'testsigning|nointegritychecks|debug\s+Yes|flightsigning'})
    SystemWarnings=@(Get-WinEvent -FilterHashtable @{LogName='System';StartTime=$os.LastBootUpTime;Level=1,2,3} -MaxEvents 500 -ErrorAction SilentlyContinue|Where-Object {$_.ProviderName -match '^(Display|amduw23g|nvlddmkm)$' -or $_.Message -match 'VEN_1002&DEV_164E|amduw23g|amdkmdag'}|Select-Object Id,Message)
    OS=$os.Caption;Build=$os.BuildNumber;Boot=$os.LastBootUpTime.ToString('o')
    BIOS=(Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion;Firmware=@($mode)
    Display=@(Get-CimInstance Win32_PnPSignedDriver|Where-Object DeviceClass -eq 'DISPLAY'|Select-Object DeviceID,DeviceName,DriverVersion,InfName,IsSigned,Signer)
    Devices=@(Get-CimInstance Win32_PnPEntity|Where-Object {$_.PNPClass -eq 'Display' -or $_.ConfigManagerErrorCode -ne 0}|Select-Object DeviceID,Name,HardwareID,CompatibleID,Service,ConfigManagerErrorCode)
    Services=@($drivers);Extras=@(Get-Service -Name 'AMD External Events Utility' -ErrorAction SilentlyContinue|Select-Object Name,Status)
    SecureBoot=Confirm-SecureBootUEFI;CI=$dg.CodeIntegrityPolicyEnforcementStatus;VBS=$dg.VirtualizationBasedSecurityStatus
    BcdChanges=@(Compare-Object (Get-Content bcd-before.txt) (bcdedit /enum '{current}'))
    Trust=@(Get-ChildItem Cert:\LocalMachine\Root,Cert:\LocalMachine\TrustedPublisher,Cert:\CurrentUser\My|Where-Object Subject -like 'CN=Core M4*'|Select-Object Thumbprint)
    Events=@(Get-WinEvent -LogName Microsoft-Windows-Kernel-PnP/Configuration -MaxEvents 500|Where-Object Message -match 'VEN_1002&DEV_164E|VEN_10DE&DEV_28E0'|Select-Object -First 8 RecordId,TimeCreated,Id,Message)
    CIWarnings=@(Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-CodeIntegrity/Operational';StartTime=$os.LastBootUpTime;Level=1,2,3} -MaxEvents 300 -ErrorAction SilentlyContinue|Where-Object Message -match 'amdkmdag|amduw23g|nvlddmkm|amdvlk|amdxx|amdxc'|Select-Object Id,Message)
    SSH=(Get-Service sshd).Status.ToString()
}
$r|ConvertTo-Json -Depth 7|Set-Content final.json -Encoding UTF8
$r.Display|Format-Table DeviceName,DriverVersion,InfName,IsSigned
$r.Services|ForEach-Object {[pscustomobject]$_}|Format-Table Name,State,Signature
$r.Firmware|ForEach-Object {[pscustomobject]$_}|Format-Table
$r.Boot
.\gpu.exe|Tee-Object -FilePath after.log
if($LASTEXITCODE){throw 'Hardware probe failed'}
