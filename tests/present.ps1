$probe = @{
    build=$id; clone=$clone; parent=$accepted; backend=$Backend; native=[bool]$Native
    exclusive=[bool]$env:CORE_EXCLUSIVE; gpuWaitDisabled=[bool]$env:CORE_SYNC
    runtime=Get-FileHash $qemu,"$(Split-Path $qemu)\libvirglrenderer-1.dll" | Select-Object Path,Hash
    gui=[bool]$Gui; phases=@{}; passed=$false
}
$path = "build-$id\$clone\presentation"
SaveJson $probe $path
gcc.exe -Os -s tests/screen.c -o "$run\screen.exe" -lgdi32
if ($Gui) {
    BuildMeter
    $probe.memory = @()
    $phases = 'vulkan','dx12'
    $batch = 'gui.cmd'
    scp.exe @opts dist/gui/debug/gui.exe tests/gui.cmd 'Administrator@127.0.0.1:C:/Core/'
} else {
    $phases = '11','11-full','12','12-full','vk','vk-full'
    $batch = 'present.cmd'
    g++.exe -static -Os -s tests/present.cpp -o "$run\present.exe" -ldxgi -ld3d11 -ld3d12 -lgdi32
    BuildDraw -Wsi
    scp.exe @opts "$run\present.exe" "$run\draw.exe" tests/present.cmd 'Administrator@127.0.0.1:C:/Core/'
}
Get-Content config/validation-os/start.cmd | Set-Content "$run\start.cmd" -Encoding ascii
if ($env:CORE_EXCLUSIVE) { Add-Content "$run\start.cmd" 'set CORE_EXCLUSIVE=1' }
Add-Content "$run\start.cmd" "call C:\Core\$batch"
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
$engines = $null
try {
    if ($V2) {
        $engines = Start-Job -FilePath "$PSScriptRoot/engines.ps1" -ArgumentList $p.Id,120
    }
    $reader = [IO.StreamReader]::new($client.GetStream())
    $writer = [IO.StreamWriter]::new($client.GetStream())
    $writer.AutoFlush = $true
    $null = $reader.ReadLine()
    Monitor @{execute='qmp_capabilities'}
    New-Item -ItemType File "$run\samples.txt" | Out-Null
    $readPhase = 'if (''C:\Core\phase.txt'' | path exists) { open --raw C:\Core\phase.txt | str trim } else { 0 }'
    # Wait for the interactive logon script before starting the first timed phase.
    if (!$Gui) {
        foreach ($attempt in 1..30) {
            $armed = (Guest $readPhase)
            if ($armed -eq 'ready') { break }
            Start-Sleep -Milliseconds 250
        }
        if ($armed -ne 'ready') { throw 'Probe did not reach the start barrier' }
    }
    scp.exe @opts "$run\start.cmd" 'Administrator@127.0.0.1:C:/Core/go.txt'
    foreach ($attempt in 1..30) {
        if ((Guest $readPhase) -in $phases) { break }
        Start-Sleep -Milliseconds 100
    }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    foreach ($i in 1..300) {
        $phase = (Guest 'open --raw C:\Core\phase.txt').Trim()
        if ($phase -eq 'done') { break }
        if ($phase -notin $phases) { throw 'Invalid phase' }
        if (!$Native -or $unified) {
            $motion = if ($i % 2) { 'mouse_move 80 10' } else { 'mouse_move -80 -10' }
            Monitor @{execute='human-monitor-command';arguments=@{'command-line'=$motion}}
            Monitor @{execute='human-monitor-command';arguments=@{'command-line'='sendkey a'}}
        }
        $file = "$phase-$i.ppm"
        if ($Gui -and ($i % 10) -eq 1) {
            $memory = & "$run\gpu-memory.exe" $p.Id nvidia | ConvertFrom-Json
            if ($LASTEXITCODE -or $memory.pid -ne $p.Id) { throw 'Missing GPU sample' }
            $probe.memory += @{phase=$phase; ms=$watch.ElapsedMilliseconds; gpu=$memory.adapters[0]}
        }
        try { if (!$Native) { Monitor @{execute='screendump';arguments=@{filename=$file}} } }
        catch {
            if ($_.Exception.Message -notmatch 'no surface') { throw }
            "$file no surface" | Add-Content "$run\scanout.log"
        }
        # Give each newly created guest window focus before testing keyboard input.
        $sample = if ($unified) { & "$run\screen.exe" $p.Id pattern unified $i }
                  elseif ($Gui -or $V2) { & "$run\screen.exe" $p.Id pattern $i click }
                  else { & "$run\screen.exe" $p.Id pattern $i }
        "$file $sample" | Tee-Object "$run\samples.txt" -Append
        Start-Sleep -Milliseconds 250
    }
    if ($env:CORE_UMD_LOG) {
        Guest 'ls C:\Windows\Temp | where name =~ dwm | each {|x| open --raw $x.name} | str join' | Set-Content "$run\dxvk.log"
        Guest 'open --raw C:\Windows\Temp\venera.log' | Set-Content "$run\venera.log"
    }
    if ($phase -ne 'done') { throw "Timed out in $phase" }
    foreach ($phase in $phases) {
        Guest "open --raw C:\Core\p$phase.txt" | Set-Content "$run\$phase.log"
    }
    # GPU scanout may have no QMP surface. Require device trace and visible HWND pixels.
    $trace = "$run\scanout.trace"
    foreach ($event in 'set_scanout_blob','res_flush') {
        if (@(Select-String $trace -Pattern $event).Count -lt 3) { throw "Missing repeated $event" }
    }
    foreach ($phase in $phases) {
        $frames = @(Get-Content "$run\samples.txt" | Where-Object { $_ -match "^$phase-\d+\.ppm .*pixel=" })
        $log = Get-Content "$run\$phase.log"
        if ($Gui) {
            $probe.phases[$phase] = @{
                samples=$frames.Count
                guest=[bool]($log -match "^PASS backend=$phase hardware=1 keys=[1-9]\d* moves=[1-9]\d* resize=1 reopen=1 frames=600$" -and !($log -match '^FAIL'))
                dynamic=[bool](($frames -match ' p24=0000ff .*p64=ff0000 ') -and ($frames -match ' p24=ff0000 .*p64=0000ff '))
            }
            continue
        }
        $probe.phases[$phase] = @{
            samples=@($frames).Count
            input=[bool]($log -match 'keys=[1-9]\d* moves=([2-9]|[1-9]\d+)')
            closed=[bool]($log -match '^closed')
            resized=[bool]($log -match '^resized')
            readback=if ($phase -like 'vk*') { [bool](($log -match 'VENUS-DRAW-PASS') -and ($log -match '^released')) }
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
        $times = @(foreach ($line in $log) {
            if ($line -match '^elapsed_us=(\d+) present_us=(\d+)') {
                [pscustomobject]@{elapsed=[long]$Matches[1]; present=[long]$Matches[2]}
            }
        })
        if ($times.Count -gt 1 -and $dynamic) {
            $cost = @($times.present | Sort-Object)
            $probe.phases[$phase].submission = @{
                firstReturnUs=$times[0].elapsed; frames=$times.Count
                rateHz=1e6*($times.Count-1)/($times[-1].elapsed-$times[0].elapsed)
                presentMedianUs=$cost[[int][Math]::Floor($cost.Count/2)]
                presentP95Us=$cost[([int][Math]::Ceiling(0.95*$cost.Count)-1)]
            }
        }
    }
    foreach ($phase in $phases) {
        $result = $probe.phases[$phase]
        if ($Gui) {
            if (!$result.guest -or !$result.dynamic) { throw "GUI verification failed in $phase" }
            continue
        }
        $log = Get-Content "$run\$phase.log"
        if ($phase -like 'vk*') {
            $expected = if ($phase -eq 'vk') { 50 } else { 25 }
            if (@($log -match 'VULKAN-QUEUED').Count -ne $expected) { throw "WSI failed in $phase" }
        } elseif (@($log -match 'target=.* present=00000000').Count -ne 12) { throw "Incomplete $phase" }
        if (!$result.readback -or !$result.input -or !$result.closed -or
            ($phase -notlike '*-full' -and !$result.resized)) { throw "Incomplete guest probe in $phase" }
        if (!$result.dynamic) { throw "No same-point red/blue transition in $phase" }
    }
    if ($unified) {
        $probe.inputSource = 'QMP'
        $samples = Get-Content "$run\samples.txt"
        $handles = @($samples | ForEach-Object { if ($_ -match ' hwnd=(\w+) ') { $Matches[1] } } | Sort-Object -Unique)
        $sizes = @($samples | ForEach-Object { if ($_ -match 'client=(\d+x\d+)') { $Matches[1] } } | Sort-Object -Unique)
        if ($handles.Count -ne 1 -or $sizes.Count -lt 2) { throw 'Expected one resized HWND' }
        $probe.hwnd = $handles[0]
        $probe.sizes = $sizes
    } elseif ($Native) {
        $samples = Get-Content "$run\samples.txt"
        $closed = ($samples -match ' closing=') -join ''
        if ($closed -notmatch ' closing=(\w+)') { throw 'Missing HWND close request' }
        $old = $Matches[1]
        $probe.reopened = [bool]($samples[9..($samples.Count-1)] -match " hwnd=(?!$old )\w+ .*pixel=")
        $sizes = $samples -match " hwnd=$old " | ForEach-Object {
            if ($_ -match 'client=(\d+x\d+)') { $Matches[1] }
        }
        $probe.resized = @($sizes | Sort-Object -Unique).Count -ge 2
        if (!$probe.reopened -or !$probe.resized) { throw 'Missing native window resize or recreation' }
    }
    $probe.passed=$true
} catch {
    $probe.failure=$_.Exception.Message
    throw
} finally {
    $client.Dispose()
    if ($engines) {
        Stop-Job $engines
        $activity = @(Receive-Job $engines -ErrorAction Continue |
            Where-Object engine -like "pid_$($p.Id)_*")
        Remove-Job $engines
        $probe.enginePeaks = @($activity | Group-Object engine | ForEach-Object {
            @{engine=$_.Name; activeSamples=$_.Count; peakPercent=($_.Group.percent | Measure-Object -Maximum).Maximum}
        })
    }
    SaveJson $probe $path
}
