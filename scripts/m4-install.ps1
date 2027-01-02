$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
Set-Location $PSScriptRoot -ErrorAction Stop
$os=Get-CimInstance Win32_OperatingSystem
if($os.BuildNumber -ne '26100' -or $os.ProductType -ne 3){throw 'Unexpected OS'}
$os.LastBootUpTime.ToString('o')
$display=Get-CimInstance Win32_PnPEntity -Filter "PNPClass='Display'"
$dev=@($display|Where-Object DeviceID -like 'PCI\VEN_1002&DEV_164E&SUBSYS_3C5117AA&REV_D8\*')
if($dev.Count -ne 1 -or $dev[0].Service -ne 'BasicDisplay'){throw 'Expected basic display target'}
if(!((reagentc /info) -match 'Windows RE status:\s+Enabled')){throw 'WinRE disabled'}
$cat='package\u0413053.cat'
$cert=New-Object System.Security.Cryptography.X509Certificates.X509Certificate2("$pwd\lab.cer")
$pin=$cert.Thumbprint
if($pin -ne (Get-AuthenticodeSignature $cat).SignerCertificate.Thumbprint -or $cert.Subject -notlike 'CN=Core M4 Display *'){throw 'Unexpected package signer'}
if((Get-FileHash package\u0413053.inf).Hash -ne '334218B309FA471CEE0D241F04FBCCABAD082723488419CAEA0B5D324D622B14'){throw 'Unexpected target INF'}
$stores='Root','TrustedPublisher'
try{
    foreach($store in $stores){Import-Certificate -FilePath "$pwd\lab.cer" -CertStoreLocation "Cert:\LocalMachine\$store"|Out-Null}
    if((Get-AuthenticodeSignature $cat).Status -ne 'Valid'){throw 'Untrusted catalog'}
    .\signtool.exe verify /q /pa /c $cat package\u0413053.inf package\B412887\amdkmdag.sys
    if($LASTEXITCODE){throw 'Catalog coverage failed'}
    pnputil /add-driver "$pwd\package\u0413053.inf" /install
    $code=$LASTEXITCODE
    "Exit=$code"
}finally{
    foreach($store in $stores){
        $path="Cert:\LocalMachine\$store\$pin"
        if(Test-Path $path){Remove-Item -LiteralPath $path}
        if(Test-Path $path){throw 'Trust cleanup failed'}
    }
    "Removed temporary trust $pin"
}
pnputil /enum-devices /instanceid $dev[0].DeviceID /services /drivers
if($code -notin 0,3010){throw 'Driver install failed'}
