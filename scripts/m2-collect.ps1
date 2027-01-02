param([ValidateSet('before','after','reboot')][string]$Phase='before')
$ErrorActionPreference='Stop'
New-Item dist/m2 -ItemType Directory -Force|Out-Null
$b=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes((Get-Content -Raw "$PSScriptRoot/m2-audit.ps1")))
foreach($i in 2,3){
    $json=ssh -o BatchMode=yes -o ConnectTimeout=8 Administrator@192.168.1.$i "powershell -NoProfile -NonInteractive -EncodedCommand $b"
    if($LASTEXITCODE){throw "SSH failed on .$i"}
    $report=$json|ConvertFrom-Json
    if($report.Devices.Count -ne 2){throw "Check target enumeration on .$i"}
    $out="dist/m2/$Phase-$i.json"
    if(Test-Path $out){throw "Preserve previous $out"}
    $json|Set-Content $out
    $report.Devices|Select-Object Id,Code,Inf,Version,Signed
}
