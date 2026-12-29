# Sourced after Ready on a fresh child of the accepted Venera disk.
$path = "build-$id\$clone\power"
$report = @{
    build=$id;clone=$clone;parent=$accepted;backend=$Backend;native=[bool]$Native;passed=$false
    boots=@();resets=@();runtime=Get-FileHash $qemu,"$(Split-Path $qemu)\libvirglrenderer-1.dll" | Select-Object Path,Hash
}
$smoke = $false
try {
    BuildMeter
    $warmCount = if ($unified) { 20 } else { 5 }
    $last = $warmCount + $(if ($unified) { 5 } else { 2 })
    foreach ($i in 0..$last) {
        $warm = $i -in 1..$warmCount
        if ($warm) {
            $watch = [Diagnostics.Stopwatch]::StartNew()
            RestartGuest
            $elapsed = $watch.Elapsed.TotalSeconds
            # The same QMP stream must have observed a guest-initiated reset.
            do {
                $event = $reader.ReadLine() | ConvertFrom-Json
                if (!$event -or $event.error -or $event.event -eq 'SHUTDOWN') { throw 'Lost guest during reset' }
            } until ($event.event -eq 'RESET')
            if (!$event.data.guest) { throw 'Unexpected host reset' }
            $report.resets += $event
        } else {
            if ($i) {
                $p = StartGuest
                Ready
            }
            $elapsed = ((Get-Date) - $p.StartTime).TotalSeconds
            $vm = Get-Content "$out\vm.json" -Raw | ConvertFrom-Json
            if ($vm.run -ne $run -or $vm.ticks -in $report.boots.ticks) { throw 'Expected new QEMU process' }
            $client = [Net.Sockets.TcpClient]::new('127.0.0.1',$qmpPort)
            $client.ReceiveTimeout = 10000
            $reader = [IO.StreamReader]::new($client.GetStream())
            $writer = [IO.StreamWriter]::new($client.GetStream())
            $writer.AutoFlush = $true
            $null = $reader.ReadLine()
            Monitor @{execute='qmp_capabilities'}
        }
        if ($unified -and (Get-Process qemu-system-x86_64 -ErrorAction Ignore | Where-Object Id -ne $p.Id)) {
            throw 'Lost exclusive QEMU session during Windows power test'
        }
        if (!(Monitor @{execute='query-status'}).running) { throw 'QMP expected a running guest' }
        ConfirmValidation
        $record = $report.boots[-1]
        $current = Get-Process -Id $p.Id
        if ($p.HasExited -or $current.Path -ne $qemu -or $current.Id -ne $vm.pid -or
            $current.StartTime.Ticks -ne $vm.ticks) { throw 'QEMU process changed' }
        $record.pid = $p.Id
        $record.ticks = $vm.ticks
        $record.winlogon = $lastBoot
        $record.driver = Guest 'sc.exe query VioGpu3D'
        $record.pnp = Guest 'C:\Core\device.exe'
        $record.rdp = Guest 'sc.exe query TermService | complete | to json -r' | ConvertFrom-Json
        if (!($record.driver -match 'RUNNING') -or !($record.pnp -match 'problem=0 started=1')) {
            throw 'Venera driver failed'
        }
        if ($record.rdp.exit_code -ne 1060 -and ($record.rdp.exit_code -ne 0 -or
            $record.rdp.stdout -notmatch 'STATE\s*:\s*1\s+STOPPED')) { throw 'Expected absent or stopped TermService' }
        if ($V2) {
            if (!$i) { Guest ('"' + $clone + '" | save U:\' + $clone + '.txt') }
            if ((Guest "open --raw U:\$clone.txt") -ne $clone) { throw 'User disk persistence failure' }
            $shellLog = $null
            foreach ($n in 1..20) {
                $desktop = Guest 'ps -l | where session_id == 1 | where name == shell.exe | select user pid mem | to json -r' | ConvertFrom-Json
                if ($desktop) {
                    $shellLog = Guest 'open --raw U:\shell.log'
                    if ($shellLog -match 'first_present_us=') { break }
                }
                Start-Sleep 1
            }
            if (!$desktop) { throw 'Missing desktop' }
            $record.desktop = $desktop
            $record.shell = $shellLog
            if (!($shellLog -match 'first_present_us=') -or !($shellLog -match 'admin_effective=0 integrity=8192')) {
                throw 'Unverified shell presentation or token'
            }
        }
        if (!$i) {
            # Run real Venus work in session 1 before the local Nu prompt.
            BuildDraw
            scp.exe @opts "$run\draw.exe" 'Administrator@127.0.0.1:C:/Core/'
            $startup = Get-Content "$root\config\validation-os\start.cmd"
            $draw = 'for %%i in (0 1) do C:\Core\draw.exe %%i > C:\Core\power-%%i.txt 2>&1'
            if ($V2) { $startup[-1] = "call C:\Core\desktop.cmd" }
            @($startup[0..($startup.Count-2)]; $draw; $startup[-1]) | Set-Content "$run\start.cmd" -Encoding ascii
            scp.exe @opts "$run\start.cmd" 'Administrator@127.0.0.1:C:/Windows/start.cmd'
        } else {
            foreach ($index in 0,1) {
                $vendor = if ($index) { 'Intel' } else { 'NVIDIA' }
                $lines = Guest "open --raw C:\Core\power-$index.txt"
                $record[$vendor] = $lines
                if (!($lines -match "^GPU .*$vendor.*driver venus") -or !($lines -match 'VENUS-DRAW-PASS') -or !($lines -match '^released') -or
                    !($lines -match 'center=ff0000ff corner=ffff0000')) { throw "Missing $vendor readback" }
            }
            # Require fresh evidence after every restart.
            Guest 'rm C:\Core\power-0.txt C:\Core\power-1.txt'
        }
        if ($unified) {
            $net = Monitor @{execute='human-monitor-command';arguments=@{'command-line'='info usernet'}}
            $record.usernet = @{
                udp=[regex]::Matches($net, '(?m)^\s*UDP\[').Count
                tcp=[regex]::Matches($net, '(?m)^\s*TCP\[').Count
            }
        }
        $record.handles = $current.HandleCount
        $record.privateBytes = $current.PrivateMemorySize64
        $record.gpu = @(Get-Counter "\GPU Process Memory(pid_$($p.Id)_*)\Dedicated Usage",
            "\GPU Process Memory(pid_$($p.Id)_*)\Shared Usage" -ErrorAction SilentlyContinue |
            ForEach-Object CounterSamples | Select-Object Path,CookedValue,Timestamp)
        if ($i) {
            $record.kmt = & "$run\gpu-memory.exe" $p.Id | ConvertFrom-Json
            if ($LASTEXITCODE -or $record.kmt.pid -ne $p.Id -or
                $record.kmt.adapters.vendor -notcontains 'NVIDIA' -or $record.kmt.adapters.vendor -notcontains 'Intel') {
                throw 'Missing per-process GPU memory data'
            }
        }
        Write-Host "Boot $i verified in QEMU $($p.Id), handles $($record.handles)"
        SaveJson $report $path
        if ($i -eq $last) {
            ValidationAudit
            $report.counts = SampleGuest
            $report.idle3d = @(Get-Counter "\GPU Engine(pid_$($p.Id)_*engtype_3D)\Utilization Percentage" -SampleInterval 1 -MaxSamples 10 |
                ForEach-Object CounterSamples | Select-Object Timestamp,InstanceName,CookedValue)
            if (!$report.idle3d) { throw 'Missing idle GPU samples' }
        }
        if ($unified -and (Get-Process qemu-system-x86_64 -ErrorAction Ignore | Where-Object Id -ne $p.Id)) {
            throw 'Lost exclusive QEMU session before power transition'
        }
        if ($i -ge $warmCount) {
            $client.Dispose()
            StopGuest $p
            $record.shutdown = $true
            SaveJson $report $path
        }
    }
    $report.passed = $true
} catch {
    $report.failure = $_.Exception.Message
    throw
} finally {
    if ($client) { $client.Dispose() }
    SaveJson $report $path
}
