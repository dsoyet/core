$ErrorActionPreference='Stop'
function Get-PackageFamilies([string]$Image) {
    $items=& dist/m7/bin/wimlib-imagex.exe dir $Image 1 --path=/Windows/servicing/Packages
    if ($LASTEXITCODE) { throw "Cannot inspect $Image" }
    $items | Where-Object {$_ -like '*.mum'} | ForEach-Object {($_ -split '~')[0].Split('\')[-1]} | Sort-Object -Unique
}
$server=Get-Content evidence/m7/server-families.txt
# Collapse architecture, language and revision variants to inventory families.

$m6=Get-PackageFamilies dist/m6/ISOFOLDER/sources/install.wim
$m7=Get-PackageFamilies dist/m7/ISOFOLDER/sources/install.wim
$all=($server+$m6+$m7) | Sort-Object -Unique
$all | ForEach-Object {
    [pscustomobject]@{Family=$_; Server=$_ -in $server; M6=$_ -in $m6; M7=$_ -in $m7}
} | Export-Csv evidence/m7/families.csv
