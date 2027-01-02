param([string]$Name,[string]$Pin)
$ProgressPreference='SilentlyContinue'
$ErrorActionPreference='Stop'
Set-Location "$env:USERPROFILE\corelab-$Name" -ErrorAction Stop
$cert=New-Object System.Security.Cryptography.X509Certificates.X509Certificate2("$pwd\lab.cer")
if($cert.Thumbprint -ne $Pin -or (Get-AuthenticodeSignature "$Name.cat").SignerCertificate.Thumbprint -ne $Pin){throw 'Unexpected signer'}
$pattern=switch($Name){'hidi2c'{'ACPI\ELAN06FA\*'} 'bthpan'{'BTH\MS_BTHPAN\*'} 'e2fn'{'PCI\VEN_8086&DEV_125C&SUBSYS_00008086*'} default{throw 'Invalid target'}}
$dev=@(Get-PnpDevice -PresentOnly|Where-Object InstanceId -like $pattern)
if($dev.Count -ne 1 -or [int]$dev[0].ConfigManagerErrorCode -ne 28){throw 'Expected one unbound target'}
$os=Get-CimInstance Win32_OperatingSystem
if($os.BuildNumber -ne '26100' -or $os.ProductType -ne 3){throw 'Unexpected OS'}
$os.LastBootUpTime.ToString('o')
$re=reagentc /info
if(!($re -match 'Windows RE status:\s+Enabled')){throw 'Check WinRE'}
bcdedit /enum '{current}'|Set-Content bcd-before.txt
pnputil /enum-drivers|Set-Content drivers-before.txt
$stores='Root','TrustedPublisher'
try{
    foreach($store in $stores){
        Import-Certificate -FilePath "$pwd\lab.cer" -CertStoreLocation "Cert:\LocalMachine\$store"|Out-Null
    }
    if((Get-AuthenticodeSignature "$Name.cat").Status -ne 'Valid'){throw 'CAT validation failed'}
    pnputil /add-driver "$pwd\$Name.inf" /install
    $result=$LASTEXITCODE
    "Exit=$result"
}finally{
    foreach($store in $stores){
        $path="Cert:\LocalMachine\$store\$Pin"
        if(Test-Path $path){Remove-Item -LiteralPath $path}
        if(Test-Path $path){throw 'Certificate removal failed'}
    }
    "Removed temporary trust $Pin"
}
pnputil /enum-devices /instanceid $dev[0].InstanceId /services /drivers
if($result -notin 0,3010){throw "Installation failed ($result)"}
if($result -eq 0 -and [int](Get-PnpDevice -InstanceId $dev[0].InstanceId).ConfigManagerErrorCode -ne 0){throw 'Device did not start'}
