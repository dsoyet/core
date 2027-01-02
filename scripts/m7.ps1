param([ValidateSet('desktop','tablet')][string]$ProfileName='desktop')
$ErrorActionPreference='Stop'
$root=(Resolve-Path .).Path
if ($env:COMPUTERNAME -ne 'CS64') { throw 'Build on CS64' }
$dir="$root\dist\m7"
$revision='6d2280111537b4a0c100d6b81ff46a30007a34f9'
if (!(Test-Path dist/m7-src)) {
    git clone --depth=1 --branch core-m7 https://github.com/dsoyet/BatUtil.git dist/m7-src
    if ($LASTEXITCODE) { throw 'Cannot fetch Converter' }
}
if ((git -C dist/m7-src rev-parse HEAD) -ne $revision -or (git -C dist/m7-src status --porcelain)) {
    throw "Expected a clean Converter at $revision"
}
New-Item $dir -ItemType Directory | Out-Null
$src=(Resolve-Path dist/m7-src/uup-converter-wimlib).Path
Copy-Item (Join-Path (scoop prefix uv) uv.exe) $dir
Copy-Item dist/m5/v/bin $dir -Recurse
Copy-Item "$src\*" $dir -Include *.cmd,*.py,*.ps1
$policy=Get-Content "$src\components.json" -Raw | ConvertFrom-Json
$policy.profile=$ProfileName
$policy | ConvertTo-Json -Depth 6 | Set-Content "$dir\components.json" -Encoding ascii
(Get-Content config/m5.ini).Replace('CustomList   =0','CustomList   =1') | Set-Content "$dir\ConvertConfig.ini" -Encoding ascii
Copy-Item config/m6-apps.txt "$dir\CustomAppsList.txt"
New-Item "$dir\UUPs" -ItemType Directory | Out-Null
foreach ($file in (Get-Content dist/m5/inputs.json -Raw | ConvertFrom-Json -AsHashtable).Keys) {
    New-Item -ItemType HardLink -Path "$dir\UUPs\$file" -Target "$root\dist\m5\UUPs\$file" | Out-Null
}
if ((Test-Path C:\MountUUP) -or (Test-Path C:\W10UIuup)) { throw 'Existing mount directory' }
$p=Start-Process cmd.exe -Verb RunAs -WindowStyle Hidden -WorkingDirectory $dir -ArgumentList "/d /c cd /d $dir && convert-UUP.cmd -qedit > convert.log 2>&1" -PassThru
$p.StartTime.ToString('o') | Set-Content "$dir\start.txt"
$p.WaitForExit()
$p.ExitTime.ToString('o') | Set-Content "$dir\end.txt"
if ($p.ExitCode -or !(Test-Path "$dir\minimal.iso") -or !(Test-Path "$dir\after.txt")) { throw 'Check converter logs' }
(Get-FileHash "$dir\minimal.iso").Hash | Set-Content "$dir\minimal.sha256"
