param([Parameter(Mandatory)][ValidateSet('hidi2c','bthpan','e2fn')][string]$Name,[Parameter(Mandatory)][ValidateSet(2,3)][int]$Node)
$ErrorActionPreference='Stop'
if(($Name -eq 'hidi2c' -and $Node -ne 3) -or ($Name -eq 'e2fn' -and $Node -ne 2)){throw 'Invalid host'}
$target="Administrator@192.168.1.$Node"
$dir="dist/m3/$Name"
$pin=([Security.Cryptography.X509Certificates.X509Certificate2]::new((Resolve-Path "$dir/lab.cer").Path)).Thumbprint
$script=Get-Content "$PSScriptRoot/m3-install.ps1" -Raw
$encoded=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes("& {`n$script`n} $Name $pin"))
ssh -o BatchMode=yes $target "powershell -NoProfile -Command New-Item corelab-$Name -ItemType Directory -ErrorAction Stop"|Out-Null
if($LASTEXITCODE){throw 'SSH failed'}
$files=(Get-ChildItem "$dir/*" -Include *.cat,*.inf,*.sys,*.dll,*.cer).FullName
scp -o BatchMode=yes @files "$($target):corelab-$Name/"
if($LASTEXITCODE){throw 'Transfer failed'}
ssh -o BatchMode=yes $target "powershell -NoProfile -NonInteractive -EncodedCommand $encoded" | Tee-Object "$dir/node-$Node-$(Get-Date -Format yyyyMMddHHmmss).log"
if($LASTEXITCODE){throw 'Remote execution failed'}
