param([Parameter(Mandatory)][ValidateSet('hidi2c','bthpan','e2fn')][string]$Name,[Parameter(Mandatory)][string]$Sdk)
$ErrorActionPreference='Stop'
$Sdk=(Resolve-Path $Sdk).Path
$intel=$Name -eq 'e2fn'
$root='dist/m2'
$source=if($intel){"$root/PRO2500/Winx64/W11"}else{"$root/images/server_2025_updated_dec/install/4/Windows/System32/DriverStore/FileRepository/$Name.inf_*"}
$dir="dist/m3/$Name"
New-Item $dir -ItemType Directory -Force|Out-Null
$manifest=Import-Csv evidence/m2/files.csv
$files=@("$Name.sys","$Name.inf")
if($intel){$files+='e2fnmsg.dll'}
foreach($leaf in $files){
    $item=Get-Item "$source/$leaf"
    if((Get-FileHash $item.FullName).Hash -notin ($manifest|Where-Object File -eq $leaf).SHA256){throw "Unexpected $leaf"}
    if($leaf -notlike '*.inf'){Copy-Item $item.FullName $dir}
}
$original=Get-Content "$source/$Name.inf" -Raw
if($intel){
    $lab="$root/lab/PRO2500-Winx64-W11-e2fn.inf"
    if((Get-FileHash $lab).Hash -ne '6B32ADF78025331595366172BDB6B33BAC3D7CE27B9BA2F77D0BFFE71E97B63C'){throw 'Unexpected M2 Intel diff'}
    $inf=Get-Content $lab -Raw
    $inf=$inf -replace '(?m)^%[^%\r\n]+%[^\r\n]*PCI\\VEN_[^\r\n]*\r?\n',''
    $inf=$inf -replace '(?m)^(\[Intel.NTamd64.10.0\.\.\.22000\])',('$1'+"`r`n"+'%E125CNC.DeviceDesc% = I226.10.0...22000, PCI\VEN_8086&DEV_125C&SUBSYS_00008086')
}else{
    $inf=Get-Content "$root/lab/images-server_2025_updated_dec-install-4-Windows-$Name.inf" -Raw
    if($inf -cne $original.Replace('NTamd64...1','NTamd64')){throw 'Unexpected M2 diff'}
    if($Name -eq 'hidi2c'){$inf=$inf.Replace('ACPI\PNP0C50','ACPI\ELAN06FA')}
    $inf=$inf.Replace('[Version]',"[Version]`r`nCatalogFile=$Name.cat")
}
$inf=$inf -replace '(?im)^Provider\s*=[^\r\n]+','Provider="Core M3 Lab"'
Set-Content "$dir/$Name.inf" $inf -Encoding Unicode -NoNewline
$expected=@{
    hidi2c='26D5A49707FA445FCA445BD8F8538B40886310E604AA7EAC3D10242C733A9FAD'
    bthpan='AD04AD899D27A30D0BDBC5001EACB841273229288AFEA0D757364F0EFBC41C48'
    e2fn='B08B595655F9E58730399CF0076EB44C699D851A72FC130FF9EDE7BEF7F34DE5'
}
if((Get-FileHash "$dir/$Name.inf").Hash -ne $expected[$Name]){throw 'Unexpected derived INF'}
Push-Location $dir -ErrorAction Stop
try{
    $cdf=@('[CatalogHeader]',"Name=$Name.cat",'PublicVersion=0x0000001','EncodingType=0x00010001','CatalogVersion=2','HashAlgorithms=SHA256','CATATTR1=0x10010001:OSAttr:2:10.0','[CatalogFiles]')
    foreach($f in $files){$cdf+="<HASH>$f=$f";$cdf+="<HASH>${f}ATTR1=0x10010001:File:$f"}
    $cdf|Set-Content package.cdf -Encoding ascii
    & "$Sdk/makecat.exe" package.cdf
    if($LASTEXITCODE){throw 'MakeCat failed'}
    $cert=New-SelfSignedCertificate -Subject "CN=Core M3 $Name $([guid]::NewGuid())" -Type CodeSigningCert -CertStoreLocation Cert:\CurrentUser\My -KeyExportPolicy NonExportable -NotAfter (Get-Date).AddDays(1)
    try{
        & "$Sdk/signtool.exe" sign /fd SHA256 /sha1 $cert.Thumbprint "$Name.cat"
        if($LASTEXITCODE){throw 'Signing failed'}
        [IO.File]::WriteAllBytes("$pwd/lab.cer",$cert.RawData)
    }finally{Remove-Item "Cert:\CurrentUser\My\$($cert.Thumbprint)" -DeleteKey}
    $cert.Thumbprint
}finally{Pop-Location}
