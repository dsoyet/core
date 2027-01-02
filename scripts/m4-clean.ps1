$ErrorActionPreference='Stop'
$root=Join-Path $env:USERPROFILE 'core-m4'
if($PSScriptRoot -ne $root){throw 'Wrong staging directory'}
foreach($folder in $root,"$root\package","$root\package\B412887"){
    if((Get-Item -LiteralPath $folder).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Unexpected link'}
}
$payload=Import-Csv "$root\derived.csv"
if($payload.Count -ne 122){throw 'Review staged package'}
$files=foreach($f in $payload){
    if($f.File -notmatch '^[\w.-]+$'){throw 'Invalid filename'}
    $path=if($f.File -in 'u0413053.cat','u0413053.inf'){"$root\package\$($f.File)"}else{"$root\package\B412887\$($f.File)"}
    if((Get-FileHash -LiteralPath $path).Hash -ne $f.SHA256){throw 'Staging hash mismatch'}
    $path
}
foreach($file in $files){Remove-Item -LiteralPath $file}
foreach($leaf in 'after.log','after.txt','bcd-before.txt','before.txt','derived.csv','derived.inf','final.json','gpu.exe','lab.cer','m4-audit.ps1','m4-inspect.ps1','m4-install.ps1','m4-package.ps1','makecat.exe','original.csv','package.cdf','setup-before.txt','signtool.exe','m4-clean.ps1'){
    Remove-Item -LiteralPath (Join-Path $root $leaf)
}
Set-Location $env:USERPROFILE -ErrorAction Stop
foreach($folder in "$root\package\B412887","$root\package",$root){[IO.Directory]::Delete($folder,$false)}
if(Test-Path -LiteralPath $root){throw 'Staging directory remains'}
'Staging removed'
