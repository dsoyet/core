# Monitor reset events only. A process exit always ends the in-place series.
$report = @{build=$id;clone=$clone;host=$env:COMPUTERNAME;boots=@();resets=@();passed=$false
    limitations=@('VGA headless','CPU sampled for five seconds');unverified=@('M2 and later');previousStage='M0';stage='M1'}
if ($Backend) { $report.stage = "M2.0-$Backend"; $report.previousStage = "M1"; $report.unverified = @("GPU") }
if ($V0) { $report.stage = if ($Control) { $Control } else { "$($variant.ToUpperInvariant())-$Backend" }; $report.previousStage = "Server Core" }
if ($V1) { $report.previousStage = 'V0'; $report.unverified = @('GPU tested separately') }
$report.binary = Get-FileHash $qemu | Select-Object Path,Hash
$report.version = (& $qemu --version)[0]
$path = "build-$id\$clone\test"
Write-Host "Report: $out\$path.json"
function CheckProcess {
    if ($p.HasExited) { throw "QEMU exited ($($p.ExitCode)): $(Get-Content "$run\qemu.err" -Tail 1)" }
    if (Select-String -Quiet -Path "$run\qemu.err" -Pattern 'WHPX: Unexpected VP exit code') {
        throw (Get-Content "$run\qemu.err" -Tail 1)
    }
    $current = Get-Process -Id $p.Id
    if ($current.StartTime.Ticks -ne $report.vm.ticks -or $current.Path -ne $qemu) { throw 'Process changed' }
}
try {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $p = StartGuest
    $report.vm = Get-Content "$out\vm.json" -Raw | ConvertFrom-Json
    SaveJson $report $path
    $client = [Net.Sockets.TcpClient]::new('127.0.0.1',$qmpPort)
    $client.ReceiveTimeout = 600000
    $stream = $client.GetStream()
    $reader = [IO.StreamReader]::new($stream)
    $writer = [IO.StreamWriter]::new($stream)
    $writer.AutoFlush = $true
    $null = $reader.ReadLine()
    $writer.WriteLine('{"execute":"qmp_capabilities"}')
    $smoke = !$V1 -and $V0 -and $Backend -eq "winq"
    $last = if ($smoke) { 0 } else { 5 }
    foreach ($i in 0..$last) {
        CheckProcess
        if ($i) {
            $watch.Restart()
            ssh.exe @sshArgs 'shutdown.exe /r /t 3'
        }
        if ($i -or !$V0 -or $Control) {
            do {
                $pending = $reader.ReadLineAsync()
                while (!$pending.Wait(2000)) {
                    CheckProcess
                    if ($watch.Elapsed.TotalMinutes -ge 10) { throw 'Guest reset timed out' }
                }
                $line = $pending.Result
                if (!$line) { CheckProcess; throw 'Lost QMP' }
                $event = $line | ConvertFrom-Json
                if ($event.event -eq 'SHUTDOWN' -or $event.error) { throw $line }
            } until ($event.event -eq 'RESET' -and $event.data.guest)
            $report.resets += $event
            SaveJson $report $path
            Write-Host "Reset $i observed in PID $($p.Id)"
        }
        ConfirmGuest $i $p $watch test
        CheckProcess
        $report.boots[$i].pid = $p.Id
        $report.boots[$i].ticks = $p.StartTime.Ticks
        SaveJson $report $path
    }
    StopGuest $p
    $report.boots[-1].shutdown = $true
    $client.Dispose()
    $coldBoots = if (!$smoke) { 6..7 }
    foreach ($i in $coldBoots) {
        $watch.Restart()
        $p = StartGuest
        $report.vm = Get-Content "$out\vm.json" -Raw | ConvertFrom-Json
        ConfirmGuest $i $p $watch test
        $report.boots[$i].pid = $p.Id
        $report.boots[$i].ticks = $p.StartTime.Ticks
        if ($i -eq 7) {
            if ($V0) {
                if (!$Control) { ValidationAudit }
                $report.counts = SampleGuest
            } else {
                $report.counts = Audit
                . "$root\tests\m1.ps1"
            }
        }
        StopGuest $p
        $report.boots[$i].shutdown = $true
        SaveJson $report $path
    }
    $report.overlay = & $img info --output=json "$run\run.qcow2" | ConvertFrom-Json
    if ($smoke -and $report.boots[0].probe.key -eq $prior.boots[0].probe.key) { throw "Reused guest host key" }
    $report.passed = $true
} catch {
    $report.failure = $_.Exception.Message
    $report.stderr = Get-Content "$run\qemu.err" -Tail 3 -ErrorAction Ignore
    if ($p -and !$p.HasExited -and $report.stderr -match 'WHPX: Unexpected VP exit code' -and
        $p.StartTime.Ticks -eq $report.vm.ticks -and $p.Path -eq $qemu) {
        Stop-Process -InputObject $p -Force
        $report.fatalExitCleanup = $true
    }
    throw
} finally {
    if ($client) { $client.Dispose() }
    SaveJson $report $path
}
