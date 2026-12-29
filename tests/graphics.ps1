$env:PATH = "$root\dist\m20\ucrt64\bin;$env:PATH"
gcc.exe -Os -Wall -s tests/window.c -o "$run\window.exe" -lgdi32 -ldxguid
$opts = @('-F','none','-P',"$sshPort",'-o','BatchMode=yes','-o','StrictHostKeyChecking=yes','-o',"UserKnownHostsFile=$run\known_hosts")
function Guest([string]$cmd) { ssh.exe @sshArgs $cmd 2>> "$run\ssh.err" }
function BuildMeter {
    cl.exe /nologo /O2 /MT /EHsc /W4 /WX "/Fo:$run\gpu-memory.obj" "/Fe:$run\gpu-memory.exe" tests/gpu-memory.cpp dxgi.lib gdi32.lib
}
function BuildDraw([switch]$Wsi) {
    $source = "$root\..\buildroot\external\probe\draw.c"
    if ((Get-FileHash $source).Hash -ne '880316A3779BB33DB1889119E2EBC7802335608BCAF9C1B3A6341FF349C4B51C') {
        throw 'Unexpected Buildroot Vulkan probe'
    }
    Copy-Item $source $run
    $relative = [IO.Path]::GetRelativePath($root,$run).Replace('\','/')
    git apply "--directory=$relative" tests/wsi.patch
    $flags = @(if ($Wsi) { '-DWSI' })
    gcc.exe -O2 @flags -I $m23 -I tests "$run\draw.c" -lvulkan-1 -o "$run\draw.exe"
}
function Ready {
    $PSNativeCommandUseErrorActionPreference = $false
    foreach ($attempt in 1..60) {
        if ($p.HasExited) { throw 'QEMU exited early' }
        $stamp = Guest 'ps -l | where name == winlogon.exe | get start_time | first | format date "%+"'
        if (!$LASTEXITCODE -and $stamp -and $stamp -ne $lastBoot) {
            $script:lastBoot = $stamp
            "$($p.Id) $stamp" | Add-Content "$run\boots.txt"
            return
        }
        Start-Sleep 2
    }
    throw 'No new Winlogon session'
}
function RestartGuest {
    Guest 'shutdown.exe /r /t 2'
    Start-Sleep 5
    Ready
}
function Monitor($command) {
    $writer.WriteLine((ConvertTo-Json $command -Compress -Depth 8))
    do {
        $response = $reader.ReadLine() | ConvertFrom-Json
        if (!$response -or $response.error) { throw "QMP failure $($response.error.desc)" }
    } while ($response.event)
    $response.return
}
function WindowTest {
    gcc.exe -Os -Wall -s tests/screen.c -o "$run\screen.exe" -lgdi32
    $client = [Net.Sockets.TcpClient]::new('127.0.0.1',$qmpPort)
    $client.ReceiveTimeout = 10000
    try {
        $reader = [IO.StreamReader]::new($client.GetStream())
        $writer = [IO.StreamWriter]::new($client.GetStream())
        $writer.AutoFlush = $true
        $null = $reader.ReadLine()
        Monitor @{execute='qmp_capabilities'}
        Start-Sleep 7
        Monitor @{execute='screendump';arguments=@{filename='window.ppm'}}
        & "$run\screen.exe" $p.Id | Tee-Object "$run\screen.log"
        $pixels = [IO.File]::ReadAllBytes("$run\window.ppm")
        $green = [Text.Encoding]::Latin1.GetString($pixels).Contains(([string][char]32+[char]192+[char]96)*256)
        Monitor @{execute='human-monitor-command';arguments=@{'command-line'='mouse_move 25 15'}}
        Start-Sleep 1
        Monitor @{execute='human-monitor-command';arguments=@{'command-line'='sendkey esc'}}
        Start-Sleep 1
        $result = Guest 'open --raw C:\Core\window.log'
        $result | Tee-Object "$run\window.log"
        if (!$green -or !($result -match 'closed key=[1-9]\d* mouse=[1-9]') -or
            ($Action -ne 'vga-control' -and (($result -match 'error=[1-9]') -or !($result -match 'adapter=')))) { throw "Window test failed, green=$green" }
    } finally { $client.Dispose() }
}
Write-Host $run
$p = StartGuest
try {
    Ready
    scp.exe @opts "$run\window.exe" 'Administrator@127.0.0.1:C:/Core/'
    if ($V2 -and $Action -eq 'provision') {
        . "$root\tests\gpu.ps1"
        scp.exe @opts config/shell.json 'Administrator@127.0.0.1:C:/Core/shell/'
        scp.exe @opts config/v2/session.cmd config/v2/desktop.cmd 'Administrator@127.0.0.1:C:/Core/'
        if ($BrowserNetwork) { Install-BrowserNetwork }
        $launcher = "$root\dist\v2\stage\user.exe"
        scp.exe @opts $launcher 'Administrator@127.0.0.1:C:/Core/'
        $expectedHash = (Get-FileHash $launcher).Hash
        if ((Guest 'open --raw C:\Core\user.exe | hash sha256') -ne $expectedHash) { throw 'Launcher mismatch' }
        Set-Content "$run\launcher.sha256" $expectedHash
        Get-FileHash $launcher,config/shell.json,config/v2/*.cmd | Select-Object Path,Hash |
            ConvertTo-Json | Set-Content "$run\desktop.json"
        if ((Guest '"U:\\" | path exists') -ne 'true') { throw 'Missing data disk' }
        Get-Content config/validation-os/start.cmd | Set-Content "$run\start.cmd" -Encoding ascii
        Add-Content "$run\start.cmd" 'call C:\Core\desktop.cmd'
        scp.exe @opts "$run\start.cmd" 'Administrator@127.0.0.1:C:/Windows/start.cmd'
        StopGuest $p
        (Get-Item "$run\run.qcow2").IsReadOnly = $true
        Set-Content "$build\provisioned" $clone
        Set-Content "$out\current.new" $id
        [IO.File]::Move("$out\current.new","$out\current",$true)
    }
    elseif ($Action -in 'present','scanout') { . "$root\tests\present.ps1" }
    elseif ($V2 -or $Action -eq 'power') { . "$root\tests\power.ps1" }
    elseif ($Action -eq 'gpu') { . "$root\tests\gpu.ps1" }
    else {
        Get-Content config/validation-os/start.cmd | Set-Content "$run\start.cmd" -Encoding ascii
        Add-Content "$run\start.cmd" 'C:\Core\window.exe > C:\Core\window.log 2>&1'
        scp.exe @opts "$run\start.cmd" 'Administrator@127.0.0.1:C:/Windows/start.cmd'
        RestartGuest
        ValidationAudit
        if ($Action -eq 'window') {
            Guest 'reg.exe query HKLM\SYSTEM\CurrentControlSet\Enum\DISPLAY /s' | Set-Content "$run\display.txt"
        }
        WindowTest
    }
} finally {
    if (!$p.HasExited) { StopGuest $p }
}
