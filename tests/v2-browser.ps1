param([switch]$Test, [ValidateSet('full','network','downloads','collision')][string]$Suite = 'full', [switch]$Repeat)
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
if ($Suite -eq 'collision') {
    $lab = '^' + [regex]::Escape($dir) + '\\build-[a-f0-9]{32}\\lab\\[a-f0-9]{32}$'
    if ($vm.run -notmatch $lab -or
        $vm.args -notcontains "if=none,id=data,format=qcow2,file=$($vm.run)\data.qcow2" -or
        $vm.args -notcontains 'user,id=net0,hostfwd=tcp:127.0.0.1:2213-:22' -or
        $vm.args -notcontains 'tcp:127.0.0.1:44215,server=on,wait=off') { throw 'Expected a disposable V2 lab' }
}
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

# Use the restricted GUI shell's existing Nushell shortcut. The ordinary
# browser profile, policies and download settings are never edited.
function Start-CollisionBrowser([string]$id) {
    $browser = (Get-Content config/shell.json -Raw | ConvertFrom-Json).apps |
        Where-Object path -eq 'C:\Core\apps\chromium\chrome.exe'
    $userData = "U:\Chromium-$id"
    $folder = "U:\Downloads\$id"
    $script = 'd' + $id.Substring(0,8)
    $flags = $browser.args.Replace('--user-data-dir=U:\Chromium', "--user-data-dir=$userData")
    if ($flags -eq $browser.args) { throw 'Unexpected browser launch arguments' }
    $last = 'open --raw U:\shell.log | lines | last'
    $previous = Invoke-BrowserGuest $last
    & "$PSScriptRoot\v2-window.ps1" -Test -Keys 'ctrl-alt-ret' -Delay 1200
    $line = Invoke-BrowserGuest $last
    if ($line -eq $previous -or $line -notmatch '^launch=&Nushell pid=(\d+)$') { throw 'No new local Nushell' }
    # Even if focus moves, only the new shell may execute this command.
    $launch = "if `$nu.pid == $($Matches[1]) { ^'$($browser.path)' $flags; exit }"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($launch))
    Invoke-BrowserGuest "mkdir '$folder' '$userData\Default'; {download: {default_directory: '$folder'}} | to json -r | save '$userData\Default\Preferences'; '$encoded' | decode base64 | save 'U:\Projects\$script.nu'"
    $keys = $script.ToCharArray() -join ','
    & "$PSScriptRoot\v2-window.ps1" -Test -Keys "s,o,u,r,c,e,spc,$keys,dot,n,u,ret" -Delay 150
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
        $fixture = @()
        if ($Suite -eq 'collision') {
            $fixture += [guid]::NewGuid().ToString('N')
            Start-CollisionBrowser $fixture[0]
        } else {
            & "$PSScriptRoot\v2-window.ps1" -Test:$Test -Keys 'ctrl-alt-spc,b' -Delay 500
        }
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
        bun tests/v2-browser.js $vm.pid $dir $port "$($vm.run)\known_hosts" $Suite @fixture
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
