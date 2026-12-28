. "$PSScriptRoot/../scripts/common.ps1"
$id = Get-Content "$out\current"
if ($id -notmatch '^[a-f0-9]{32}$') { throw 'Invalid build' }
$dir = "$out\m20\winq"
$qemu = "$dir\qemu-system-x86_64.exe"
$build = "$dir\build-$id"
$clone = Get-Content "$build\active"
if ($clone -notmatch '^[a-f0-9]{32}$') { throw 'Invalid disk' }
$parent = "$build\$clone"
$test = Get-Content "$parent\test.json" -Raw | ConvertFrom-Json
if (!$test.passed -or !$test.boots[-1].shutdown -or $test.binary.Hash -ne (Get-FileHash $qemu).Hash) {
    throw 'Require a completed Windows run on this binary'
}
$installer = Get-Item "$root\..\venera\venera-setup-0.2.5.193.c71bd5d.exe"
if ((Get-FileHash $installer).Hash -ne 'BCBA564F832FD0557353305AF4D4578224DD0F731DFF56EBA30CD18EE7355607') { throw 'Invalid installer' }
$linux = Get-ChildItem "$out\m20" -Directory -Filter 'linux-*' | Where-Object {
    (Test-Path "$_\qemu.sha256") -and (Get-Content "$_\qemu.sha256") -eq $test.binary.Hash -and
    (Test-Path "$_\m22\sync.json") -and (Get-Content "$_\m22\sync.json" -Raw | ConvertFrom-Json).drained -and
    (Test-Path "$_\m3\report.txt") -and (Get-Content "$_\m3\gpu.json" -Raw | ConvertFrom-Json).passed
} | Select-Object -First 1
if (!$linux) { throw 'Run the Linux GPU regression first' }
$run = "$out\m20\venera-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory $run | Out-Null
Write-Host $run
& $img create -q -f qcow2 -F qcow2 -b "$parent\run.qcow2" "$run\venera.qcow2"
$opts = @('-F','none','-o','Port=22201','-o','BatchMode=yes','-o','ConnectTimeout=4',
    '-o','ServerAliveInterval=5','-o','ServerAliveCountMax=3','-o','StrictHostKeyChecking=yes',
    '-o','HostKeyAlias=[127.0.0.1]:2201','-o',"UserKnownHostsFile=$parent\known_hosts")
$login = 'Administrator@127.0.0.1'
$params = @('-nodefaults','-machine','q35,usb=off','-accel','whpx','-cpu','host','-smp','8','-m','8G',
    '-L',"$dir\share",'-vga','none','-device','virtio-vga-gl,blob=on,hostmem=1G,venus=on','-display','sdl,gl=on',
    '-drive',"if=pflash,format=raw,readonly=on,file=$code",'-drive','file=venera.qcow2,format=qcow2,if=virtio',
    '-netdev','user,id=n,hostfwd=tcp:127.0.0.1:22201-:22','-device','virtio-net-pci,netdev=n')
$report = @{binary=$test.binary;parent=$parent;args=$params;passed=$false;boots=@()}
function Guest([string]$script) {
    $b = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes('$ErrorActionPreference="Stop";'+$script))
    ssh.exe @opts $login "powershell.exe -NoProfile -NonInteractive -OutputFormat Text -EncodedCommand $b" 2>> "$run\ssh.err"
}
function WaitBoot {
    $PSNativeCommandUseErrorActionPreference = $false
    $limit = (Get-Date).AddMinutes(4)
    do {
        if ($p.HasExited -or (Get-Date) -gt $limit) { throw 'Venera SSH timeout or QEMU exit' }
        Start-Sleep 3
        $boot = Guest 'if ($env:COMPUTERNAME -ne "CORE-M1") {throw "Wrong guest"};(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.Ticks'
    } until (!$LASTEXITCODE -and $boot -match '^\d+$' -and $boot -notin $report.boots)
    $report.boots += $boot
    Write-Host "SSH ready $boot"
}
function Reboot {
    Guest 'shutdown.exe /r /t 3'
    WaitBoot
}
function Probe($file,$arguments='') {
    $cmd = @"
Set-Location C:\Core
`$app = Start-Process .\$file $arguments -RedirectStandardOutput C:\Core\stdout.txt -RedirectStandardError C:\Core\stderr.txt -PassThru
`$null = `$app.Handle
if (!`$app.WaitForExit(120000)) { `$app.Kill(); throw 'Probe timeout' }
@{exit=`$app.ExitCode;output=@(Get-Content stdout.txt,stderr.txt | ForEach-Object { [string]`$_ })} | ConvertTo-Json -Compress
"@
    Guest $cmd | ConvertFrom-Json
}
$p = Start-Process $qemu -ArgumentList $params -WorkingDirectory $run -PassThru -WindowStyle Hidden -RedirectStandardError "$run\qemu.err" -RedirectStandardOutput "$run\qemu.log"
$report.pid = $p.Id
try {
    WaitBoot
    scp.exe @opts $installer.FullName "$m23\d3d-m23.exe" "$m23\draw-m23.exe" "$out\m20\ucrt64\bin\vulkan-1.dll" "${login}:/C:/Core/"
    $report.sign = Guest 'if ($env:COMPUTERNAME -ne "CORE-M1") { throw "Wrong guest" }; bcdedit.exe /set "{current}" testsigning on; if ($LASTEXITCODE) {throw "Test signing failed"}'
    Reboot
    $report.install = Probe $installer.Name "-ArgumentList '/S'"
    if ($report.install.exit -notin 0,3010) { throw "Install failed: $($report.install.exit)" }
    Reboot
    $report.gpu = Guest 'Get-CimInstance Win32_PnPEntity | Where-Object Service -eq VioGpu3D | Select-Object Name,Service,ConfigManagerErrorCode | ConvertTo-Json -Compress' | ConvertFrom-Json
    $report.devices = Probe 'draw-m23.exe' "-ArgumentList '--list'"
    $report.vk = Probe 'draw-m23.exe' "-ArgumentList '0'"
    $report.d3d11 = Probe 'd3d-m23.exe'
    $report.d3d12 = Probe 'd3d-m23.exe' "-ArgumentList '12'"
    $report.ssh = Guest 'hostname.exe'
    $report.passed = $report.gpu.Service -eq 'VioGpu3D' -and $report.gpu.ConfigManagerErrorCode -eq 0 -and
        $report.ssh -eq 'CORE-M1' -and $report.devices.exit -eq 0 -and $report.vk.exit -eq 0 -and
        $report.d3d11.exit -eq 0 -and $report.d3d12.exit -eq 0
    if (!$report.passed) { throw 'Venera checks failed' }
} catch {
    $report.failure = $_.Exception.Message
    throw
} finally {
    $report | ConvertTo-Json -Depth 6 | Set-Content "$run\test.json"
    if (!$p.HasExited -and $report.boots.Count) {
        try { Guest 'Get-Content C:\ProgramData\Venera\setup.log -Tail 60' | Set-Content "$run\setup.log" } catch {}
        Guest 'shutdown.exe /s /t 3'
        if (!$p.WaitForExit(120000)) { throw 'Venera shutdown timeout' }
    }
}
