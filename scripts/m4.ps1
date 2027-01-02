param([Parameter(Mandatory)][ValidateSet('prepare','install','audit','clean')][string]$Phase,
    [string]$Sdk="$env:TEMP/Share/compiler/c/bin/10.0.22621.0/x64")
$ErrorActionPreference='Stop'
$target='Administrator@192.168.1.3'
$root='dist/m4'
function Invoke-LabCommand([string]$Command){
    ssh -o BatchMode=yes -o ConnectTimeout=10 $target $Command
    if($LASTEXITCODE){throw "Remote command failed ($LASTEXITCODE)"}
}
function Send-LabFiles([string[]]$Files){
    scp -o BatchMode=yes @Files "$($target):core-m4/"
    if($LASTEXITCODE){throw 'Transfer failed'}
}
function Receive-LabFiles([string[]]$Files){
    $paths=$Files|ForEach-Object {"$($target):core-m4/$_"}
    scp -o BatchMode=yes @paths "$root/"
    if($LASTEXITCODE){throw 'Evidence transfer failed'}
}
function Invoke-LabScript([string]$File){
    Send-LabFiles "scripts/$File"
    Invoke-LabCommand "powershell -NoProfile -NonInteractive -File core-m4/$File"
}
switch($Phase){
    prepare {
        if(!(Test-Path "$root/gpu.exe")){throw 'Build the probe first'}
        Invoke-LabCommand 'mkdir core-m4'
        Send-LabFiles "$Sdk/makecat.exe","$Sdk/signtool.exe","$root/gpu.exe"
        Invoke-LabScript 'm4-inspect.ps1'
        Receive-LabFiles 'before.txt','setup-before.txt','original.csv','bcd-before.txt'
        Invoke-LabCommand 'core-m4\gpu.exe baseline'|Tee-Object "$root/before.log"
        scp -o BatchMode=yes "$($target):D:/HD/Display adapters/AMD Radeon(TM) 610M_32.0.11016.14003/u0413053.inf" "$root/"
        if($LASTEXITCODE){throw 'No original INF'}
        & "$PSScriptRoot/m4-inf.ps1"
        Send-LabFiles "$root/derived.inf"
        Invoke-LabScript 'm4-package.ps1'
        Receive-LabFiles 'derived.csv','package.cdf'
    }
    install {
        Invoke-LabScript 'm4-install.ps1'|Tee-Object "$root/install.log"
        Invoke-LabCommand 'core-m4\gpu.exe'|Tee-Object "$root/installed.log"
    }
    audit {
        Send-LabFiles "$root/gpu.exe"
        Invoke-LabScript 'm4-audit.ps1'
        Receive-LabFiles 'final.json','after.log','after.txt'
    }
    clean {
        & "$PSScriptRoot/m4-verify.ps1" -Root $root
        Invoke-LabScript 'm4-clean.ps1'
    }
}
