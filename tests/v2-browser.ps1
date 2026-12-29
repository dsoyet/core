param([switch]$Test, [ValidateSet('full','network','downloads')][string]$Suite = 'full', [switch]$Repeat)
# Launch via the local shell, audit the guest listener, then forward CDP only for this test.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location -LiteralPath $root
$dir = "$root\dist\v2"
$port = 2212
if ($Test) { $dir += '\test'; $port++ }
$vm = Get-Content "$dir\vm.json" -Raw | ConvertFrom-Json
if ((Get-Process -Id $vm.pid).StartTime.Ticks -ne $vm.ticks) { throw 'Stale V2 instance' }
if ($Suite -ne 'full' -and !$Test) { throw 'Extended checks require a disposable guest' }
$ssh = @('-F','none','-p',"$port",'-o','BatchMode=yes','-o','ConnectTimeout=5',
    '-o','StrictHostKeyChecking=yes','-o',"UserKnownHostsFile=$($vm.run)\known_hosts",
    '-o','PreferredAuthentications=publickey')
$target = 'Administrator@127.0.0.1'
function Invoke-BrowserGuest([string]$command) {
    $lines = ssh.exe @ssh $target $command
    if ($LASTEXITCODE) { throw 'Browser SSH query failed' }
    $lines
}
function Get-ChromiumProcesses {
    $command = "ps -l | where name =~ '(?i)^chrome\.exe$' | select pid session_id mem | to json -r"
    Invoke-BrowserGuest $command | ConvertFrom-Json
}

function Invoke-BrowserPass([string]$dir) {
    if (@(Get-ChromiumProcesses).Count) { throw 'Close Chromium before the lifecycle test' }
    $oldPath = $env:PATH
    $oldVk = $env:WINQ_BLOB_VK
    $report = [ordered]@{passed=$false; qemu=$vm.pid}
    $tunnel = $null
    try {
        $env:PATH = "$root\dist\m20\ucrt64\bin;$oldPath"
        gcc.exe -Os -s tests/screen.c -o "$dir\screen.exe" -lgdi32
        if ($LASTEXITCODE) { throw 'Cannot build screen probe' }
        $env:PATH = $oldPath
        $env:WINQ_BLOB_VK = '1'
        $watch = [Diagnostics.Stopwatch]::StartNew()
        & "$PSScriptRoot\v2-window.ps1" -Test:$Test -Keys 'ctrl-alt-spc,b' -Delay 500
        do {
            $report.listeners = @(Invoke-BrowserGuest 'netstat.exe -ano -p TCP' | Where-Object { $_ -match '^\s*TCP\s+\S+:9222\s+\S+\s+LISTENING' })
            if ($report.listeners.Count) { break }
            Start-Sleep -Milliseconds 400
        } while ($watch.Elapsed.TotalSeconds -lt 45)
        $report.processes = @(Get-ChromiumProcesses)
        if ($report.listeners.Count -ne 1 -or $report.listeners[0] -notmatch '^\s*TCP\s+127\.0\.0\.1:9222\s+\S+\s+LISTENING\s+(\d+)\s*$') {
            throw 'Expected only a guest loopback CDP listener'
        }
        $browser = [int]$Matches[1]
        if (!($report.processes | Where-Object { $_.pid -eq $browser -and $_.session_id -eq 1 })) {
            throw 'CDP listener does not belong to local Chromium'
        }
        $report.launchToListenerMs = $watch.ElapsedMilliseconds
        $forward = @('-N','-o','ExitOnForwardFailure=yes','-L','127.0.0.1:9223:127.0.0.1:9222')
        $tunnel = Start-Process ssh.exe -ArgumentList ($ssh + $forward + $target) -WindowStyle Hidden -PassThru -RedirectStandardError "$dir\browser-ssh.log"
        foreach ($i in 1..20) {
            if ($tunnel.WaitForExit(200)) { throw 'SSH tunnel failed' }
            $socket = Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort 9223 -State Listen -OwningProcess $tunnel.Id -ErrorAction Ignore
            if ($socket) { break }
        }
        if (!$socket) { throw 'SSH loopback forwarding unavailable' }
        bun tests/v2-browser.js $vm.pid $dir $port "$($vm.run)\known_hosts" $Suite
        $report.browserChecks = $LASTEXITCODE -eq 0
        foreach ($i in 1..10) {
            $report.remaining = @(Get-ChromiumProcesses)
            if (!$report.remaining.Count) { break }
            Start-Sleep -Milliseconds 500
        }
        $result = Get-Content "$dir\browser.json" -Raw | ConvertFrom-Json
        if ($Suite -ne 'full') {
            $report.passed = [bool]($report.browserChecks -and $result.passed -and $result.suite -eq $Suite -and
                $result.version.protocolVersion -and $result.browserClose -and !$report.remaining.Count)
            if (!$report.passed) { throw "Chromium $Suite verification failed, inspect browser.json" }
            return
        }
        $report.cdp = [bool]($result.version.protocolVersion -and $result.local.input -and
            $result.local.networkEvent -eq 'Network.responseReceived' -and
            $result.closedTabs.Count -eq 7 -and $result.browserClose -and !$report.remaining.Count)
        $download = $result.download
        if ($download.guid -match '^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$') {
            $query = "let file = 'U:\Downloads\$($download.guid)'; if (`$file | path exists) { open --raw `$file | hash sha256 }"
            $report.downloadSha256 = Invoke-BrowserGuest $query
        }
        $report.downloadVerified = $report.downloadSha256 -eq '457d45aebf0555d0490eec3fd2356e6abbac5aae0bbca19c373ed7e175a50178'
        if (!$report.downloadVerified -or !$report.cdp -or !$report.browserChecks) { throw 'Chromium verification failed, inspect browser.json' }
        $report.passed = $true
    } catch {
        $report.failure = $_.Exception.Message
        throw
    } finally {
        if ($tunnel -and !$tunnel.HasExited) { $tunnel.Kill() }
        $env:WINQ_BLOB_VK = $oldVk
        $env:PATH = $oldPath
        $report | ConvertTo-Json -Depth 5 | Set-Content "$dir\browser-lifecycle.json"
    }
}
if (!$Repeat) { Invoke-BrowserPass $dir; return }
$failed = $false
$series = New-Item -ItemType Directory "$dir\$Suite-$([guid]::NewGuid().ToString('N'))"
Write-Host $series
foreach ($i in 1..2) {
    $destination = New-Item -ItemType Directory "$series\$i"
    try {
        Invoke-BrowserPass $destination.FullName
    } catch {
        $failed = $true
        Write-Warning $_
    }
}
if ($failed) { throw "Chromium restart checks failed, inspect $series" }
