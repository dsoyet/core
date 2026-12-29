param([ValidateSet('prepare','run','ssh','stop','test','browser','zed','sample')][string]$Action)
. "$PSScriptRoot/common.ps1"
$out += '\ltsc'
CheckDirectory $out
$runtime = "$out\native-min"
$qemu = "$runtime\qemu-system-x86_64.exe"
$base = "$out\base.qcow2"
$sshPort = 2216
$qmpPort = 44216
$target = 'coreadmin@127.0.0.1'
$opts = @('-F','none','-o',"Port=$sshPort",'-o','BatchMode=yes','-o','ConnectTimeout=4',
    '-o','StrictHostKeyChecking=yes','-o',"UserKnownHostsFile=$out\known_hosts")
function Guest([string]$command) {
    $command = '$ProgressPreference="SilentlyContinue";' + $command
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    ssh.exe @opts $target "powershell.exe -NoProfile -NonInteractive -OutputFormat Text -EncodedCommand $encoded"
}
function Get-Instance {
    if (Test-Path "$out\vm.json") {
        $vm = Get-Content "$out\vm.json" -Raw | ConvertFrom-Json
        $p = Get-Process -Id $vm.pid -ErrorAction Ignore
        if ($p -and $p.StartTime.Ticks -eq $vm.ticks -and $p.Path -eq $qemu) { return $p }
    }
}
function Confirm-Runtime {
    $pins = Get-Content config/v27.json -Raw | ConvertFrom-Json
    $bundles = @{
        'native-min'='3B14DA2581488C5F57C546A6E098C8F9AA88F1F2B4BD637BD5939F0D270B4898'
        renderer='564113B4F5155532260DDA30B229DBD3ABB9C8ADC898A5D1BC1AECE26240BC4F'
    }
    foreach ($name in $bundles.Keys) {
        $zip = "$root\dist\v27\$name.zip"
        if ((Get-FileHash $zip).Hash -ne $bundles[$name]) { throw "Unexpected $zip" }
        $dir = "$out\$name"
        CheckDirectory $dir
        tar.exe -xf $zip -C $dir
        $meta = Get-Content "$dir\build.json" -Raw | ConvertFrom-Json
        if ($meta.variant -ne $name -or $meta.rendererCommit -ne $pins.renderer -or
            $meta.runtimeSHA256 -ne (Get-FileHash "$dir\runtime.json").Hash -or
            ($name -eq 'native-min' -and ($meta.qemuCommit -ne $pins.qemu -or $meta.qemu -notlike '*11.2.0 *'))) {
            throw "Release mismatch $name"
        }
        foreach ($item in (Get-Content "$dir\runtime.json" -Raw | ConvertFrom-Json)) {
            if ((Get-FileHash "$dir\$($item.name)").Hash -ne $item.Hash) { throw "Invalid $($item.name)" }
        }
    }
    if ((Get-FileHash "$runtime\libvirglrenderer-1.dll").Hash -ne (Get-FileHash "$out\renderer\libvirglrenderer-1.dll").Hash -or
        (Get-FileHash $img).Hash -ne 'D248C5850385C93E74EEB6D33B86052733D03F4C73C89513757998DE0CA00F9A' -or
        (Get-FileHash $code).Hash -ne '3C50FF1F61152D1D859C091714B2EB491FCABA53AEFDB6449714DE12CC31DFAE') {
        throw 'Renderer, disk utility or UEFI mismatch'
    }
}
function Start-Ltsc([bool]$firstBoot) {
    if (Get-Instance) { throw 'LTSC is already running' }
    Confirm-Runtime
    if (!(Get-Item $base).IsReadOnly) { throw 'Expected a read-only base' }
    foreach ($file in 'base','run','data') {
        $path = "$out\$file.qcow2"
        if (!(Test-Path $path)) {
            if ($file -eq 'data') { & $img create -q -f qcow2 $path 32G }
            elseif ($file -eq 'run') { & $img create -q -f qcow2 -F qcow2 -b $base $path }
        }
        if ((Get-Item $path).LinkType) { throw "Unexpected disk link $file" }
        $disk = & $img info --output=json $path | ConvertFrom-Json
        $parent = if ($file -eq 'run') { $base }
        $size = if ($file -eq 'data') { 32GB } else { 64GB }
        if ($disk.format -ne 'qcow2' -or $disk.'virtual-size' -ne $size -or $disk.'full-backing-filename' -ne $parent) {
            throw "Unexpected LTSC disk $file"
        }
    }
    # Keep provisioning offline. SLIRP still permits explicit host forwards.
    $network = "user,id=net0,hostfwd=tcp:127.0.0.1:$sshPort-:22"
    if ($firstBoot) { $network += ',restrict=on' }
    $params = @('-nodefaults','-machine','q35,usb=off','-accel','whpx','-cpu','host',
        '-smp','8,sockets=1,cores=8,threads=1','-m','8G','-drive',"if=pflash,format=raw,readonly=on,file=$code",
        '-drive','if=none,id=os,format=qcow2,file=run.qcow2','-device','virtio-blk-pci,drive=os',
        '-drive','if=none,id=data,format=qcow2,file=data.qcow2','-device','virtio-blk-pci,drive=data,serial=CoreLTSCData',
        '-netdev',$network,'-device','virtio-net-pci,netdev=net0',
        '-qmp',"tcp:127.0.0.1:$qmpPort,server=on,wait=off",'-vga','none','-display','win32-vulkan',
        '-device','virtio-vga-gl,blob=on,hostmem=1G,venus=on','-L',"$runtime\share")
    $env:WINQ_BLOB_GL = $env:WINQ_BLOB_VK = $null
    $p = Start-Process $qemu -ArgumentList $params -WindowStyle Normal -WorkingDirectory $out -PassThru `
        -RedirectStandardError "$out\qemu.err" -RedirectStandardOutput "$out\qemu.log"
    SaveJson @{pid=$p.Id;ticks=$p.StartTime.Ticks;run=$out;args=$params} vm
    Start-Sleep 2
    if ($p.HasExited) { throw (Get-Content "$out\qemu.err" -Raw) }
    $modules = @((Get-Process -Id $p.Id).Modules.ModuleName)
    if (!$modules -or $modules -match '^SDL.*\.dll$') { throw 'SDL exclusion check failed' }
    $p
}
function Wait-Desktop($p) {
    $PSNativeCommandUseErrorActionPreference = $false
    $first = if (!(Test-Path "$out\known_hosts")) { @('-o','StrictHostKeyChecking=accept-new') } else { @() }
    while (!$p.HasExited -and (Get-Date) -lt $p.StartTime.AddMinutes(12)) {
        $ready = ssh.exe @first @opts $target 'if exist C:\Core\session-error.txt (type C:\Core\session-error.txt) else (tasklist.exe /fi "imagename eq shell.exe" /fo csv /nh)' 2>> "$out\ssh.err"
        if (!$LASTEXITCODE -and !$sshSeconds) {
            $sshSeconds = ((Get-Date) - $p.StartTime).TotalSeconds
            Write-Host "SSH ready after $sshSeconds seconds"
        }
        if (!$LASTEXITCODE -and $ready -match '^"shell.exe","[0-9]+","Console"') {
            $seconds = ((Get-Date) - $p.StartTime).TotalSeconds
            SaveJson @{pid=$p.Id;sshSeconds=$sshSeconds;desktopSeconds=$seconds} startup
            Write-Host "Desktop detected after $seconds seconds"
            return
        }
        if (!$LASTEXITCODE -and $ready -match 'at <ScriptBlock>') { throw "Desktop setup failed: $ready" }
        Start-Sleep 2
    }
    throw 'No console shell. Inspect the LTSC window, ssh.err and qemu.err'
}
function Stop-Ltsc($p) {
    $null = $p.Handle
    ssh.exe @opts $target 'shutdown.exe /s /t 3'
    if (!$p.WaitForExit(180000) -or $p.ExitCode -ne 0) { throw 'Guest shutdown failed' }
}
$p = Get-Instance
if ($Action -eq 'prepare') {
    if ($p) { throw 'Stop LTSC before preparing runtime' }
    Confirm-Runtime
    return
}
if (!$p -and $Action -in 'run','test') {
    if (!(Test-Path "$out\run.qcow2")) {
        $p = Start-Ltsc $true
        Wait-Desktop $p
        Stop-Ltsc $p
    }
    $p = Start-Ltsc $false
    Wait-Desktop $p
}
if (!$p) { throw 'No running LTSC guest' }
switch ($Action) {
    run { Write-Host "LTSC PID $($p.Id)" }
    ssh { ssh.exe @opts $target }
    stop { Stop-Ltsc $p }
    test { . "$root\tests\ltsc-gpu.ps1" }
    zed { . "$root\tests\ltsc-zed.ps1" }
    browser { . "$root\tests\ltsc-browser.ps1" }
    sample {
        $metrics = Guest (Get-Content tests/ltsc-sample.ps1 -Raw) | ConvertFrom-Json
        $metrics | Add-Member baseAllocatedBytes ((& $img info --output=json $base | ConvertFrom-Json).'actual-size')
        SaveJson $metrics sample
        $metrics
    }
}
