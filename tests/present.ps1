$probe = @{
    build=$id; clone=$clone; parent=$accepted; backend=$Backend; native=[bool]$Native
    exclusive=[bool]$env:CORE_EXCLUSIVE; gpuWaitDisabled=[bool]$env:CORE_SYNC
    runtime=Get-FileHash $qemu,"$(Split-Path $qemu)\libvirglrenderer-1.dll" | Select-Object Path,Hash
    phases=@{}; passed=$false
}
$path = "build-$id\$clone\presentation"
SaveJson $probe $path
g++.exe -static -Os -s tests/present.cpp -o "$run\present.exe" -ldxgi -ld3d11 -ld3d12 -lgdi32
gcc.exe -Os -s tests/screen.c -o "$run\screen.exe" -lgdi32
Copy-Item "$root\..\buildroot\external\probe\draw.c" $run
$relative = [IO.Path]::GetRelativePath($root,$run).Replace('\','/')
git apply "--directory=$relative" tests/wsi.patch
gcc.exe -O2 -DWSI -I $m23 "$run\draw.c" -lvulkan-1 -o "$run\wsi.exe"
scp.exe @opts "$run\present.exe" "$run\wsi.exe" tests/present.cmd 'Administrator@127.0.0.1:C:/Core/'
Get-Content config/validation-os/start.cmd | Set-Content "$run\start.cmd" -Encoding ascii
if ($env:CORE_EXCLUSIVE) { Add-Content "$run\start.cmd" 'set CORE_EXCLUSIVE=1' }
Add-Content "$run\start.cmd" 'call C:\Core\present.cmd'
scp.exe @opts "$run\start.cmd" 'Administrator@127.0.0.1:C:/Windows/start.cmd'
if ($env:CORE_UMD_LOG) {
    Guest 'reg.exe add HKLM\SOFTWARE\Venera /v VENERA_LOG /t REG_SZ /d C:\Windows\Temp\venera.log /f'
    Guest 'reg.exe add HKLM\SOFTWARE\Venera /v DXVK_LOG_PATH /t REG_SZ /d C:\Windows\Temp /f'
    Guest 'reg.exe add HKLM\SOFTWARE\Venera /v DXVK_LOG_LEVEL /t REG_SZ /d info /f'
    Guest 'reg.exe add HKLM\SOFTWARE\Venera /v VENERA_VERBOSE /t REG_SZ /d 1 /f'
}
if ($env:CORE_SYNC) {
    Guest 'reg.exe add HKLM\SOFTWARE\Venera /v VENERA_PRESENT_GPU_WAIT /t REG_SZ /d 0 /f'
}
StopGuest $p
$p = StartGuest
Ready
$client = [Net.Sockets.TcpClient]::new('127.0.0.1',$qmpPort)
$client.ReceiveTimeout = 10000
try {
    $reader = [IO.StreamReader]::new($client.GetStream())
    $writer = [IO.StreamWriter]::new($client.GetStream())
    $writer.AutoFlush = $true
    $null = $reader.ReadLine()
    Monitor @{execute='qmp_capabilities'}
    scp.exe @opts "$run\start.cmd" 'Administrator@127.0.0.1:C:/Core/go.txt'
    foreach ($attempt in 1..30) {
        if ((Guest 'ls C:\Core | where name =~ phase.txt | is-not-empty') -eq 'true') { break }
        Start-Sleep 1
    }
    $seen = @{}
    foreach ($i in 1..200) {
        $phase = (Guest 'open --raw C:\Core\phase.txt').Trim()
        if ($phase -eq 'done') { break }
        if ($phase -notin '11','12','11-full','12-full','vk','vk-full') { throw 'Invalid phase' }
        $seen[$phase]++
        $motion = if ($i % 2) { 'mouse_move 15 10' } else { 'mouse_move -15 -10' }
        Monitor @{execute='human-monitor-command';arguments=@{'command-line'=$motion}}
        Monitor @{execute='human-monitor-command';arguments=@{'command-line'='sendkey a'}}
        $file = "$phase-$i.ppm"
        try { Monitor @{execute='screendump';arguments=@{filename=$file}} }
        catch {
            if ($_.Exception.Message -notmatch 'no surface') { throw }
            "$file no surface" | Add-Content "$run\scanout.log"
        }
        $sample = & "$run\screen.exe" $p.Id pattern
        "$file $sample" | Tee-Object "$run\samples.txt" -Append
        Start-Sleep -Milliseconds 250
    }
    if ($env:CORE_UMD_LOG) {
        Guest 'ls C:\Windows\Temp | where name =~ dwm | each {|x| open --raw $x.name} | str join' | Set-Content "$run\dxvk.log"
        Guest 'open --raw C:\Windows\Temp\venera.log' | Set-Content "$run\venera.log"
    }
    if ($phase -ne 'done') { throw "Timed out in $phase" }
    foreach ($phase in '11','11-full','12','12-full','vk','vk-full') {
        Guest "open --raw C:\Core\p$phase.txt" | Set-Content "$run\$phase.log"
    }
    if (@(Select-String -Path "$run\vk.log" -Pattern 'VULKAN-QUEUED').Count -ne 50) { throw 'WSI failed' }
    if (@(Select-String -Path "$run\vk-full.log" -Pattern 'VULKAN-QUEUED').Count -ne 25) { throw 'Fullscreen WSI failed' }
    foreach ($api in '11','11-full','12','12-full') {
        $frames = Get-Content "$run\$api.log"
        if (@($frames -match 'target=.* present=00000000').Count -ne 12 -or !($frames -match '^closed')) { throw "Incomplete $api" }
    }
    # GPU scanout may have no QMP surface. Require device trace and visible HWND pixels.
    $trace = "$run\scanout.trace"
    foreach ($event in 'set_scanout_blob','res_flush') {
        if (@(Select-String $trace -Pattern $event).Count -lt 3) { throw "Missing repeated $event" }
    }
    if ($seen.Count -lt 6) { throw 'Missing phase samples' }
    foreach ($phase in $seen.Keys) {
        $frames = Get-Content "$run\samples.txt" | Where-Object { $_ -match "^$phase-\d+\.ppm .*pixel=" }
        $log = Get-Content "$run\$phase.log"
        $probe.phases[$phase] = @{
            samples=@($frames).Count
            input=[bool]($log -match 'keys=[1-9]\d* moves=[1-9]')
            closed=[bool]($log -match '^closed')
            resized=[bool]($log -match '^resized')
            readback=if ($phase -like 'vk*') { [bool]($log -match 'VENUS-DRAW-PASS') }
                     else { @($log -match '^target=(ff0000ff|ffff0000) ').Count -eq 12 }
        }
        $dynamic = $false
        foreach ($point in "pixel","p22","p42","p62","p24","p44","p64","p26","p46","p66") {
            if (($frames -match " $point=0000ff\b") -and ($frames -match " $point=ff0000\b")) {
                $dynamic = $true
                break
            }
        }
        $probe.phases[$phase].dynamic=$dynamic
    }
    foreach ($phase in '11','11-full','12','12-full','vk','vk-full') {
        $result = $probe.phases[$phase]
        if (!$result.readback -or !$result.input -or !$result.closed -or
            ($phase -notlike '*-full' -and !$result.resized)) { throw "Incomplete guest probe in $phase" }
        if (!$result.dynamic) { throw "No same-point red/blue transition in $phase" }
    }
    $probe.passed=$true
} catch {
    $probe.failure=$_.Exception.Message
    throw
} finally {
    $client.Dispose()
    SaveJson $probe $path
}
