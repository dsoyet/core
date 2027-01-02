$ErrorActionPreference='Stop'
$root='dist/m4'
$src="$root/u0413053.inf"
if((Get-FileHash $src).Hash -ne '50A669B9E5BBC872C1B97087ED1A7A01DC4AE94E68D174AEDDEDE1DE6CBF6E58'){throw 'Expected exported Lenovo 32.0.11016.14003 INF'}
$lines=Get-Content $src -Encoding Latin1
$section=''
$out=foreach($line in $lines){
    if($line -match '^\[(.+)\]'){$section=$Matches[1]}
    if($section -eq 'Manufacturer' -and $line -like '%ATI%*'){'%ATI% = ATI.Mfg, NTamd64.10.0.3..26100';continue}
    if($section -like 'ATI.Mfg.*'){
        if($line -eq '[ATI.Mfg.NTamd64.10.0.1..16299]'){'[ATI.Mfg.NTamd64.10.0.3..26100]'}
        if($line.EndsWith('PCI\VEN_1002&DEV_164E&SUBSYS_3C5117AA&REV_D8')){$line}
        continue
    }
    if($line -like 'Provider=*'){'Provider="Core M4 Lab"';continue}
    if($line -match '^(CopyINF|AddComponent|AddService\s*=\s*AMD External Events|CopyFiles\s*=\s*R300.AMDKMPFD|HKLM,.*Services\\Atierecord)'){continue}
    if($section -match '^(DS\.|SourceDisksFiles)' -and $line -match '^[^,=]+\.exe\b|^vulkan(-|32|64)|^amdkmpfd\.'){continue}
    $line
}
if(@($out -match 'PCI\\VEN_').Count -ne 1){throw 'Unexpected device coverage'}
[IO.File]::WriteAllLines("$pwd/$root/derived.inf",$out,[Text.Encoding]::Latin1)
git diff --no-index --no-ext-diff -- $src "$root/derived.inf"|Set-Content "$root/display.diff"
if($LASTEXITCODE -ne 1){throw 'Expected INF differences'}
Get-FileHash "$root/derived.inf"
