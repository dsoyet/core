$p='G:\Windows\System32\DriverStore\FileRepository\amduw23e.inf_amd64_ce98ba9f70970cfc'
$d='D:\HD\Display adapters\AMD Radeon(TM) 610M_32.0.11016.14003'
$inf="$d\u0413053.inf"
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
Set-Location $PSScriptRoot -ErrorAction Stop
pnputil /enum-devices /class Display /deviceids /drivers /services|Set-Content before.txt
bcdedit /enum '{current}'|Set-Content bcd-before.txt
Confirm-SecureBootUEFI
reagentc /info|Select-String 'status'
Get-CimInstance -Namespace root/Microsoft/Windows/DeviceGuard Win32_DeviceGuard|Format-List VirtualizationBasedSecurityStatus,CodeIntegrityPolicyEnforcementStatus
$sections=(Get-Content C:\Windows\INF\setupapi.dev.log -Raw) -split '(?m)^>>>  \['
$sections|Where-Object {$_ -like 'Device Install (DiShowUpdateDevice) - PCI\VEN_1002*'}|Select-Object -Last 1|Set-Content setup-before.txt
$cat="$d\u0413053.cat"
$sig=Get-AuthenticodeSignature $cat
$sig.SignerCertificate.Subject
if($sig.Status -ne 'Valid'){throw 'Invalid OEM catalog'}
$alt='G:\Windows\System32\DriverStore\FileRepository\u0413053.inf_amd64_5cfc3aecc828cb79'
$rows=foreach($f in Get-ChildItem $d -Recurse -File){
    $rel=$f.FullName.Substring($d.Length+1)
    $hash=(Get-FileHash $f.FullName).Hash
    $verified='Catalog'
    if($f.Extension -ne '.cat'){
        .\signtool.exe verify /q /pa /c $cat $f.FullName 2>&1|Out-Null
        $verified=$LASTEXITCODE
    }
    [pscustomobject]@{File=$rel;SHA256=$hash;CAT=$verified;SameAsOldOS=($hash -eq (Get-FileHash "$alt\$rel").Hash)}
}
$rows|Export-Csv original.csv -NoTypeInformation
$rows|Group-Object CAT,SameAsOldOS|Format-Table Count,Name
