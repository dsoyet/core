$ErrorActionPreference='Stop'
$root=(Resolve-Path .).Path
if ($env:COMPUTERNAME -ne 'CS64') { throw 'Build on CS64' }
$dir="$root\dist\m6"
New-Item $dir -ItemType Directory | Out-Null
$src=(Get-Item dist/m5/d809cde79511462c8b6f1f4f31000ad7/source).FullName
Copy-Item "$src\bin" $dir -Recurse
Copy-Item "$src\*.cmd" $dir
(Get-Content config/m5.ini).Replace('CustomList   =0','CustomList   =1') | Set-Content "$dir\ConvertConfig.ini" -Encoding ascii
Copy-Item config/m6-apps.txt "$dir\CustomAppsList.txt"
$path="$dir\convert-UUP.cmd"
$batch=[IO.File]::ReadAllText($path,[Text.Encoding]::Latin1)
if (!$batch.Contains('ISOFOLDER baseline.iso') -or $batch.Contains('call :DismHostON')) { throw 'Unexpected M5 source' }
$batch=$batch.Replace('call :DismHostOFF','rem Preserve host mitigations').Replace('baseline.iso','minimal.iso')
$batch=$batch.Replace("call :appx_wim`r`n","call :appx_wim`r`npowershell.exe -NoProfile -File `"$root\scripts\m6-offline.ps1`" `"%_mount%`" >>`"$dir\offline.log`" 2>&1`r`n")
if (!$batch.Contains('m6-offline')) { throw 'Missing servicing hook' }
[IO.File]::WriteAllText($path,$batch,[Text.Encoding]::Latin1)
New-Item "$dir\UUPs" -ItemType Directory | Out-Null
foreach ($file in (Get-Content dist/m5/inputs.json -Raw | ConvertFrom-Json -AsHashtable).Keys) {
    New-Item -ItemType HardLink -Path "$dir\UUPs\$file" -Target "$root\dist\m5\UUPs\$file" | Out-Null
}
if ((Test-Path C:\MountUUP) -or (Test-Path C:\W10UIuup)) { throw 'Existing mount directory' }
$p=Start-Process cmd.exe -Verb RunAs -WindowStyle Hidden -WorkingDirectory $dir -ArgumentList "/d /c cd /d $dir && convert-UUP.cmd -qedit > convert.log 2>&1" -PassThru
$p.StartTime.ToString('o') | Set-Content "$dir\start.txt"
$p.WaitForExit()
$p.ExitTime.ToString('o') | Set-Content "$dir\end.txt"
if (!(Test-Path "$dir\minimal.iso") -or !(Test-Path "$dir\offline.log")) { throw 'Check converter logs' }
