param([Parameter(Mandatory)][ValidateSet('e2fn','bthpan','hidi2c')][string]$Name,[Parameter(Mandatory)][ValidateSet(2,3)][int]$Node)
$ErrorActionPreference='Stop'
$target="Administrator@192.168.1.$Node"
$dir="dist/m3/$Name"
$checks=foreach($leaf in @("$Name.sys","$Name.inf","$Name.cat","lab.cer",'bcd-before.txt','drivers-before.txt')+$(if($Name -eq 'e2fn'){@('e2fnmsg.dll')}else{@()})){
    if(!$leaf){continue}
    $file="$dir/$leaf"
    if($leaf -like '*-before.txt'){
        $file="$dir/$Node-$leaf"
        scp -o BatchMode=yes "$($target):corelab-$Name/$leaf" $file
        if($LASTEXITCODE){throw 'Backup failed'}
    }
    "'$leaf'='$((Get-FileHash $file).Hash)'"
}
$script=@'
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$folder=Join-Path $env:USERPROFILE 'corelab-NAME'
if((Get-Item -LiteralPath $folder).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Unexpected link'}
$expected=@{
CHECKS
}
foreach($entry in $expected.GetEnumerator()){
    $path=Join-Path $folder $entry.Key
    if((Get-FileHash -LiteralPath $path).Hash -ne $entry.Value){throw 'Unexpected contents'}
}
foreach($leaf in $expected.Keys){Remove-Item -LiteralPath (Join-Path $folder $leaf)}
if(!(Get-ChildItem -LiteralPath $folder -Force)){[IO.Directory]::Delete($folder,$false)}
Test-Path -LiteralPath $folder
'@
$b=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($script.Replace('NAME',$Name).Replace('CHECKS',($checks -join [Environment]::NewLine))))
ssh -o BatchMode=yes $target "powershell -NoProfile -NonInteractive -EncodedCommand $b"
if($LASTEXITCODE){throw 'Cleanup failed'}
