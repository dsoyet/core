# Run the existing scanout probes inside the ordinary user's interactive desktop.
. "$PSScriptRoot/draw.ps1"
$run = "$out\gpu"
CheckDirectory $run
$env:PATH = "$root\dist\m20\ucrt64\bin;$env:PATH"
BuildDraw -Wsi
g++.exe -static -Os -s tests/present.cpp -o "$run\present.exe" -ldxgi -ld3d11 -ld3d12 -lgdi32
gcc.exe -Os -s tests/screen.c -o "$run\screen.exe" -lgdi32
$driver = Guest @'
$ErrorActionPreference = 'Stop'
if (Test-Path C:\Core\session-error.txt) { throw (Get-Content C:\Core\session-error.txt -Raw) }
$d = Get-CimInstance Win32_PnPSignedDriver -Filter "DeviceClass='DISPLAY'" | Where-Object DeviceName -like '*Venera*'
if ($d.DriverVersion -ne '0.2.5.193' -or (Get-Service VioGpu3D).Status -ne 'Running') { throw 'Missing Venera' }
$d | Select-Object DeviceName,DriverVersion,DeviceID | ConvertTo-Json -Compress
'@ | ConvertFrom-Json
scp.exe @opts "$run\present.exe" "$run\draw.exe" "${target}:C:/Core/shell/"
$client = [Net.Sockets.TcpClient]::new('127.0.0.1',$qmpPort)
$client.ReceiveTimeout = 5000
$report = @{driver=$driver;inputSource='QMP';phases=@{}}
try {
    $reader = [IO.StreamReader]::new($client.GetStream())
    $writer = [IO.StreamWriter]::new($client.GetStream())
    $writer.AutoFlush = $true
    $null = $reader.ReadLine()
    Monitor @{execute='qmp_capabilities'}
    foreach ($phase in '11','12','vk') {
        $command = if ($phase -eq 'vk') { 'draw.exe 0' } else { "present.exe $phase" }
        $id = [guid]::NewGuid().ToString('N')
        $launch = @'
$ErrorActionPreference = 'Stop'
$principal = New-ScheduledTaskPrincipal -UserId core -LogonType Interactive -RunLevel Limited
$action = New-ScheduledTaskAction -Execute cmd.exe -Argument '/d /c C:\Core\shell\COMMAND > %TEMP%\ID.log 2>&1'
Register-ScheduledTask -TaskName CoreDraw -Action $action -Principal $principal -Force | Out-Null
Start-ScheduledTask CoreDraw
'@
        Guest ($launch.Replace('COMMAND',$command).Replace('ID',$id))
        $time = [Diagnostics.Stopwatch]::StartNew()
        $frames = @(while ($time.Elapsed.TotalSeconds -lt 10) {
            $delta = if ($time.ElapsedMilliseconds % 400 -lt 200) { 60 } else { -60 }
            foreach ($line in "mouse_move $delta 0",'sendkey a') {
                $null = Monitor @{execute='human-monitor-command';arguments=@{'command-line'=$line}}
            }
            & "$run\screen.exe" $p.Id pattern unified 0
            Start-Sleep -Milliseconds 120
        })
        $frames | Set-Content "$run\$phase.samples"
        $log = ssh.exe @opts $target "type C:\Users\core\AppData\Local\Temp\$id.log"
        $log | Set-Content "$run\$phase.log"
        $dynamic = $false
        foreach ($point in 'pixel','p22','p42','p62','p24','p44','p64','p26','p46','p66') {
            if (($frames -match " $point=0000ff\b") -and ($frames -match " $point=ff0000\b")) { $dynamic=$true }
        }
        $report.phases[$phase] = @{
            dynamic=$dynamic
            input=[bool]($log -match 'keys=[1-9]\d* moves=[1-9]\d*')
            closed=[bool]($log -match '^closed')
            readback=if ($phase -eq 'vk') {
                [bool](($log -match 'VENUS-DRAW-PASS') -and ($log -match '^released') -and @($log -match 'VULKAN-QUEUED').Count -eq 50)
            } else { @($log -match '^target=(ff0000ff|ffff0000) .*present=00000000').Count -eq 12 }
        }
        $report.phases[$phase] | Format-Table
    }
    $handles = @(Get-Content "$run\*.samples" | ForEach-Object { if ($_ -match 'hwnd=(\w+)') { $Matches[1] } } | Sort-Object -Unique)
    if ($handles.Count -ne 1) { throw 'Expected a single visible Vulkan display' }
    $report.hwnd = $handles[0]
    foreach ($phase in $report.phases.Keys) {
        if ($report.phases[$phase].Values -contains $false) { throw "Incomplete $phase verification" }
    }
} finally {
    $client.Dispose()
    SaveJson $report gpu-result
    Guest 'Unregister-ScheduledTask CoreDraw -Confirm:$false -ErrorAction SilentlyContinue'
}
