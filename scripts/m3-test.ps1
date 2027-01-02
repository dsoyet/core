param([int]$Node,[string]$Label)
$ErrorActionPreference='Stop'
$b=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes((Get-Content "$PSScriptRoot/m3-probe.ps1" -Raw)))
$json=ssh -o BatchMode=yes -o ConnectTimeout=6 Administrator@192.168.1.$Node "powershell -NoProfile -NonInteractive -EncodedCommand $b"
if($LASTEXITCODE){throw 'SSH failed'}
$obj=$json|ConvertFrom-Json
$json|Set-Content "dist/m3/$Label-$Node.json"
$obj|Format-List Boot,SecureBoot,VBS,CI,Trust,SSH
$obj.Devices|Format-Table Name,ConfigManagerErrorCode,Service
$obj.Drivers|Format-Table Name,State,Signature,Path
$obj.Network|Format-Table Name,Status,LinkSpeed,InterfaceDescription
