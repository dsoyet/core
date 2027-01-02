param([ValidateSet('m6','m7')][string]$Image='m7')
$ErrorActionPreference='Stop'
$root=(Resolve-Path .).Path
$dir="$root\dist\m7-$Image"
New-Item $dir -ItemType Directory | Out-Null
New-Item -ItemType HardLink -Path "$dir\minimal.iso" -Target "$root\dist\$Image\minimal.iso" | Out-Null
$lab="$dir\lab"
New-Item $lab -ItemType Directory -Force | Out-Null
(Get-Content config/m6-lab.xml -Raw).Replace('__SET_EPHEMERAL_LAB_PASSWORD__',([guid]::NewGuid().ToString('N')+'Z!7')) | Set-Content "$lab\answer.xml" -Encoding utf8
(Get-Content scripts/m6-audit.cmd -Raw).Replace('  call :audit >C:\second.txt', "  powershell -NoProfile -ExecutionPolicy Bypass -File C:\measure.ps1 >C:\metrics.txt 2>&1`r`n  type C:\metrics.txt >COM1`r`n  call :audit >C:\second.txt") | Set-Content "$lab\audit.cmd" -Encoding ascii
Copy-Item scripts/m7-measure.ps1 "$lab\measure.ps1"
Copy-Item config/m6-disk.txt "$lab\disk.txt"
(Get-Content scripts/m6-deploy.cmd -Raw).Replace('wpeutil reboot', "copy %~dp0measure.ps1 W:\measure.ps1 || exit /b 1`r`nwpeutil reboot") | Set-Content "$lab\deploy.cmd" -Encoding ascii
& "$root\dist\m6\bin\cdimage.exe" -o -m -lLAB $lab "$dir\lab.iso"
if ($LASTEXITCODE) { throw 'Lab ISO failed' }
$qemu=(Get-Command qemu-system-x86_64.exe).Source
$code=Join-Path (Split-Path $qemu) 'share\edk2-x86_64-code.fd'
if (!(Test-Path "$dir\minimal.iso")) { throw 'Missing Minimal ISO' }
if (Get-Process qemu-system-x86_64 -ErrorAction SilentlyContinue) { throw 'QEMU in use' }
if (Test-Path "$dir\lab.qcow2") { throw 'Expected a fresh disk' }
qemu-img.exe create -f qcow2 "$dir\lab.qcow2" 80G
if ($LASTEXITCODE) { throw 'Cannot create disk' }
$params=@('-machine','q35','-smbios','type=1,product=CoreM6Q35','-accel','whpx','-cpu','host','-smp','8,sockets=1,cores=8,threads=1','-m','8G',
 '-drive',"if=pflash,format=raw,readonly=on,file=$code",
 '-drive','file=lab.qcow2,format=qcow2,if=ide,index=0',
 '-drive','file=minimal.iso,media=cdrom,if=ide,index=2,readonly=on',
 '-drive','file=lab.iso,media=cdrom,if=ide,index=3,readonly=on',
 '-boot','once=d','-nic','none','-display','none','-vga','std',
 '-serial','file:serial.log','-monitor','tcp:127.0.0.1:44266,server=on,wait=off')
$p=Start-Process $qemu -ArgumentList $params -WorkingDirectory $dir -WindowStyle Hidden -PassThru -RedirectStandardError "$dir\qemu.err" -RedirectStandardOutput "$dir\qemu.log"
$p.Id | Set-Content "$dir\pid"



