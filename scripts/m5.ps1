param([switch]$Probe)
. "$PSScriptRoot/common.ps1"
$base = "$out\ltsc\base.qcow2"
if (!(Get-Item $base).IsReadOnly) { throw 'Expected read-only LTSC base' }
$work = "$out\m5"
CheckDirectory $work
$run = "$work\$([guid]::NewGuid().ToString('N'))"
CheckDirectory $run
$qemu = (Get-Command qemu-system-x86_64.exe).Source
$code = Join-Path (Split-Path $qemu) 'share\edk2-x86_64-code.fd'
$port = 2256
$target = 'coreadmin@127.0.0.1'
$opts = @('-F','none','-o',"Port=$port",'-o','BatchMode=yes','-o','ConnectTimeout=5',
    '-o','StrictHostKeyChecking=accept-new','-o',"UserKnownHostsFile=$run\known_hosts")
function Invoke-Builder([string]$cmd) {
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes('$ErrorActionPreference="Stop";$ProgressPreference="SilentlyContinue";'+$cmd))
    ssh.exe @opts $target "powershell.exe -NoProfile -NonInteractive -OutputFormat Text -EncodedCommand $encoded"
}
qemu-img.exe create -q -f qcow2 -F qcow2 -b $base "$run\builder.qcow2"
qemu-img.exe resize -q "$run\builder.qcow2" 128G
$params = @('-nodefaults','-machine','q35','-accel','whpx','-cpu','host','-smp','8','-m','8G',
    '-drive',"if=pflash,format=raw,readonly=on,file=$code",
    '-drive','if=none,id=os,format=qcow2,file=builder.qcow2','-device','virtio-blk-pci,drive=os,serial=CoreM5Builder',
    '-qmp','tcp:127.0.0.1:44256,server=on,wait=off',
    '-netdev',"user,id=n,restrict=on,hostfwd=tcp:127.0.0.1:$port-:22",
    '-device','virtio-net-pci,netdev=n','-display','none','-vga','std')
Write-Host $run
$p = Start-Process $qemu -ArgumentList $params -WorkingDirectory $run -WindowStyle Hidden -PassThru `
    -RedirectStandardError "$run\qemu.err" -RedirectStandardOutput "$run\qemu.log"
try {
    while (!$p.HasExited -and (Get-Date) -lt $p.StartTime.AddMinutes(8)) {
        Start-Sleep 5
        try {
            $id = Invoke-Builder '(Get-CimInstance Win32_ComputerSystem).Model' 2>> "$run\ssh.err"
            if ($id) { break }
        } catch { continue }
    }
    if ($p.HasExited -or !$id) { throw "Builder unavailable. See $run" }
    Invoke-Builder 'Get-Volume -DriveLetter C | Select-Object SizeRemaining; whoami.exe'
    Invoke-Builder @'
    $partition = Get-Partition -DriveLetter C
    $disk = Get-Disk -Number $partition.DiskNumber
    if ($disk.SerialNumber.Trim() -ne 'CoreM5Builder' -or $disk.Size -ne 128GB -or !$disk.IsBoot) { throw 'Unexpected builder disk' }
    $max = (Get-PartitionSupportedSize -DriveLetter C).SizeMax
    Resize-Partition -DriveLetter C -Size $max
    if ((Get-Volume -DriveLetter C).SizeRemaining -lt 80GB) { throw 'Insufficient builder space' }
    (Get-Volume -DriveLetter C).SizeRemaining
'@
    if ($Probe) { return }
    $cfg = Get-Content config/m5.json -Raw | ConvertFrom-Json
    if ((Get-FileHash "$work\v.7z").Hash -ne $cfg.sha256 -or
        (Get-FileHash "$work\inputs.json").Hash -ne $cfg.manifest) { throw 'Input lock mismatch' }
    $stage = "$run\source"
    7z.exe x "$work\v.7z" "-o$stage" | Out-Null
    Copy-Item config/m5.ini "$stage\ConvertConfig.ini" -Force
    $batch = "$stage\convert-UUP.cmd"
    $source = [IO.File]::ReadAllText($batch,[Text.Encoding]::Latin1)
    if ($source.Split('call :DismHostON').Count -ne 2) { throw 'Unexpected converter' }
    $source = $source.Replace('call :DismHostON','rem Keep builder mitigation settings')
    # Timestamp and output path must not depend on guest WMI or locale.
    $source = $source.Replace('-t%isotime% -l%DVDLABEL% ISOFOLDER %DVDISO%.ISO',
        '-t12/09/2026,00:00:00 -lCORE_W11_X64 ISOFOLDER baseline.iso')
    $source = $source.Replace('if exist ISOFOLDER\ rmdir /s /q ISOFOLDER\','rem Preserve media in disposable builder')
    if (!$source.Contains('ISOFOLDER baseline.iso')) { throw 'Unexpected cdimage invocation' }
    [IO.File]::WriteAllText($batch,$source,[Text.Encoding]::Latin1)
    $inventory = Get-Content "$work\inputs.json" -Raw | ConvertFrom-Json -AsHashtable
    foreach ($file in $inventory.Keys) {
        if ((Get-FileHash -LiteralPath "$work\UUPs\$file").Hash -ne $inventory[$file][0]) { throw "Invalid $file" }
        New-Item -ItemType HardLink -Path "$stage\UUPs\$file" -Target "$work\UUPs\$file" | Out-Null
    }
    tar.exe -cf "$run\input.tar" -C $stage .
    scp.exe @opts "$run\input.tar" "${target}:C:/input.tar"
    try {
        Invoke-Builder @'
        New-Item -ItemType Directory C:\M5 | Out-Null
        Set-Location C:\M5
        tar.exe -xf C:\input.tar
        if ($LASTEXITCODE) { throw 'Input extraction failed' }
        Remove-Item -LiteralPath C:\input.tar
        Set-Content C:\convert.log 'Starting converter'
        cmd.exe /d /c 'convert-UUP.cmd -qedit > C:\convert.log 2>&1'
        if ((Get-ChildItem ErrorLog_*.txt) -or (Select-String -Path C:\convert.log -Pattern 'Dism.exe operation failed|==== ERROR ====|Error: [0-9]+')) { throw 'Converter reported errors' }
        $iso = @(Get-ChildItem *.iso)
        if ($iso.Count -ne 1) { throw 'Expected a single ISO' }
        Move-Item -LiteralPath $iso[0].FullName -Destination C:\baseline.iso
        (Get-FileHash C:\baseline.iso).Hash | Set-Content C:\baseline.sha256 -Encoding ascii
'@
    } finally {
        scp.exe @opts "${target}:C:/convert.log" "$run\convert.log"
    }
    scp.exe @opts "${target}:C:/baseline.sha256" "$run\baseline.sha256"
    scp.exe @opts "${target}:C:/baseline.iso" "$run\baseline.iso"
} finally {
    if (!$p.HasExited -and $id) {
        Invoke-Builder 'shutdown.exe /s /t 0'
        if (!$p.WaitForExit(120000)) { throw "Builder still running PID $($p.Id)" }
    } elseif (!$p.HasExited) { $p.Kill() }
}
& "$PSScriptRoot/m5-verify.ps1" -RunId (Split-Path -Leaf $run)
