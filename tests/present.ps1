g++.exe -static -Os -s tests/present.cpp -o "$run\present.exe" -ldxgi -ld3d11 -ld3d12 -lgdi32
gcc.exe -Os -s tests/screen.c -o "$run\screen.exe" -lgdi32
Copy-Item "$root\..\buildroot\external\probe\draw.c" $run
$relative = [IO.Path]::GetRelativePath($root,$run).Replace('\','/')
git apply "--directory=$relative" tests/wsi.patch
gcc.exe -O2 -DWSI -I $m23 "$run\draw.c" -lvulkan-1 -o "$run\wsi.exe"
scp.exe @opts "$run\present.exe" "$run\wsi.exe" tests/present.cmd 'Administrator@127.0.0.1:C:/Core/'
Get-Content config/validation-os/start.cmd | Set-Content "$run\start.cmd" -Encoding ascii
Add-Content "$run\start.cmd" 'call C:\Core\present.cmd'
scp.exe @opts "$run\start.cmd" 'Administrator@127.0.0.1:C:/Windows/start.cmd'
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
    # GL scanout may have no software QMP surface. Require device trace and visible SDL pixels.
    $trace = "$run\scanout.trace"
    foreach ($event in 'set_scanout_blob','res_flush') {
        if (@(Select-String $trace -Pattern $event).Count -lt 3) { throw "Missing repeated $event" }
    }
    if ($seen.Count -lt 6) { throw 'Missing phase samples' }
    foreach ($phase in $seen.Keys) {
        $frames = Get-Content "$run\samples.txt" | Where-Object { $_ -match "^$phase-\d+.ppm .*pixel=" }
        $log = Get-Content "$run\$phase.log"
        if (!($log -match 'keys=[1-9]\d* moves=[1-9]') -or !($log -match '^closed')) { throw "Input or close failed in $phase" }
        if ($phase -like 'vk*' -and !($log -match 'VENUS-DRAW-PASS')) { throw "No source readback in $phase" }
        if (!($frames -match 'pixel=0000ff$') -or !($frames -match 'pixel=ff0000$')) {
            throw "Missing red/blue SDL transition in $phase"
        }
    }
} finally { $client.Dispose() }
