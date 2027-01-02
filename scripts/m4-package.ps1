$p='G:\Windows\System32\DriverStore\FileRepository\amduw23e.inf_amd64_ce98ba9f70970cfc'
$d='D:\HD\Display adapters\AMD Radeon(TM) 610M_32.0.11016.14003'
$inf="$d\u0413053.inf"
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
Set-Location $PSScriptRoot -ErrorAction Stop
if((Get-FileHash derived.inf).Hash -ne '334218B309FA471CEE0D241F04FBCCABAD082723488419CAEA0B5D324D622B14'){throw 'Unexpected INF'}
if((Get-FileHash "$d\u0413053.cat").Hash -ne '5265C87AC645A284849B56F9967BFD1603764718F45A110A292EA1AE8307ED0C'){throw 'Unexpected catalog'}
$manifest=Import-Csv original.csv
if($manifest.Count -ne 136 -or ($manifest|Where-Object CAT -notin '0','Catalog')){throw 'OEM verification failed'}
New-Item package\B412887 -ItemType Directory -ErrorAction Stop|Out-Null
Copy-Item derived.inf package\u0413053.inf
$source=[regex]::Match((Get-Content derived.inf -Raw),'(?ms)^\[SourceDisksFiles\].*?(?=^\[)').Value
$files=@('u0413053.inf')
foreach($m in [regex]::Matches($source,'(?m)^([\w.-]+)\s*=\s*1\b')){
    $rel='B412887\'+$m.Groups[1].Value
    Copy-Item -LiteralPath "$d\$rel" -Destination "package\$rel"
    if((Get-FileHash "package\$rel").Hash -ne ($manifest|Where-Object File -eq $rel).SHA256){throw "Mismatch $rel"}
    $files+=$rel
}
if($files.Count -lt 100){throw 'Missing graphics payload'}
Set-Location package -ErrorAction Stop
$cdf=@('[CatalogHeader]','Name=u0413053.cat','PublicVersion=0x0000001','EncodingType=0x00010001','CatalogVersion=2','HashAlgorithms=SHA256','CATATTR1=0x10010001:OSAttr:2:10.0','[CatalogFiles]')
foreach($rel in $files){
    $leaf=Split-Path $rel -Leaf
    $cdf+="<HASH>$leaf=$rel"
    $cdf+="<HASH>$($leaf)ATTR1=0x10010001:File:$leaf"
}
$cdf|Set-Content ..\package.cdf -Encoding Ascii
Copy-Item ..\package.cdf package.cdf
..\makecat.exe package.cdf
if($LASTEXITCODE){throw 'Catalog build failed'}
Remove-Item -LiteralPath package.cdf
$cert=New-SelfSignedCertificate -Subject "CN=Core M4 Display $([guid]::NewGuid())" -Type CodeSigningCert -CertStoreLocation Cert:\CurrentUser\My -KeyExportPolicy NonExportable -NotAfter (Get-Date).AddDays(1)
try{
    ..\signtool.exe sign /fd SHA256 /sha1 $cert.Thumbprint u0413053.cat
    if($LASTEXITCODE){throw 'Catalog signing failed'}
    [IO.File]::WriteAllBytes("$PSScriptRoot\lab.cer",$cert.RawData)
}finally{Remove-Item "Cert:\CurrentUser\My\$($cert.Thumbprint)" -DeleteKey}
$cert.Thumbprint
"Files: $($files.Count)"
Get-ChildItem -Recurse -File|ForEach-Object {[pscustomobject]@{File=$_.Name;SHA256=(Get-FileHash $_.FullName).Hash}}|Export-Csv ..\derived.csv -NoTypeInformation
