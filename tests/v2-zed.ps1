param([switch]$Test)
# Use only with a clean development profile. Input is sent through the guest keyboard.
$ErrorActionPreference = 'Stop'
$dir = "$PSScriptRoot\..\dist\v2"
$port = 2212
if ($Test) { $dir += '\test'; $port++ }
$vm = Get-Content "$dir\vm.json" -Raw | ConvertFrom-Json
$ssh = @('-F','none','-p',"$port",'-o','BatchMode=yes','-o','ConnectTimeout=5',
    '-o','StrictHostKeyChecking=yes','-o',"UserKnownHostsFile=$($vm.run)\known_hosts",
    '-o','PreferredAuthentications=publickey','Administrator@127.0.0.1')
function Invoke-ZedGuest([string]$command) {
    $output = ssh.exe @ssh $command
    if ($LASTEXITCODE) { throw "Guest command failed ($LASTEXITCODE)" }
    $output
}
function Get-ZedProcesses([string]$name) {
    $query = "ps -l | where session_id == 1 | where name =~ '(?i)^$name\.exe$' | select pid name mem | to json -r"
    Invoke-ZedGuest $query | ConvertFrom-Json
}
function Send-ZedKeys([string]$chord,[int]$delay=230) {
    & "$PSScriptRoot\v2-window.ps1" -Test:$Test -Keys $chord -Delay $delay
}
function Save-ZedFrame([string]$name) {
    $frame = & "$PSScriptRoot\v2-window.ps1" -Test:$Test -Capture "zed-$name"
    $report.frames[$name] = (Get-FileHash -LiteralPath $frame).Hash
}
function Open-ZedProject([string]$phase) {
    Send-ZedKeys 'alt-f2,z' 450
    foreach ($i in 1..10) {
        $app = @(Get-ZedProcesses 'zed')
        if ($app.Count) { break }
        Start-Sleep -Milliseconds 500
    }
    Start-Sleep -Seconds 3
    Save-ZedFrame "$phase-project"
    $report[$phase] = @(Get-ZedProcesses 'zed')
    if (!$report[$phase].Count) { throw 'Zed did not remain running' }
    Send-ZedKeys 'ctrl-p' 500
    Send-ZedKeys ($stem.ToCharArray() -join ',') 125
    Send-ZedKeys 'ret' 800
    Save-ZedFrame "$phase-editor"
}
function Test-ZedFile([string]$expected) {
    $actual = Invoke-ZedGuest "open --raw $file | encode base64"
    $content = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($actual))
    ($content -replace '\r?\n','') -ceq $expected
}
function Get-ZedWindowCount {
    Send-ZedKeys 'alt-f2' 450
    $log = Invoke-ZedGuest 'open --raw U:\shell.log'
    Send-ZedKeys 'esc'
    $lines = @($log | Where-Object { $_ -match '^launcher windows=\d+$' })
    if ($lines.Count) { [int]($lines[-1].Split('=')[1]) }
}

$stem = 'v2' + [guid]::NewGuid().ToString('N').Substring(0,8)
$file = "U:\Projects\$stem.txt"
$seed = "核心-$stem"
$report = [ordered]@{
    pid=$vm.pid;file=$file;frames=[ordered]@{};editSave=$false;reopenSave=$false
    visualReview='Check text, terminal, second window, thread and auth UI in client PNGs'
}
try {
    if ((Get-Process -Id $vm.pid).StartTime.Ticks -ne $vm.ticks) { throw 'Stale V2 instance' }
    if (@(Get-ZedProcesses 'zed').Count -or !(Get-ZedProcesses 'shell')) {
        throw 'Requires the desktop shell with Zed closed'
    }
    if (!$Test -and (Invoke-ZedGuest 'ls -a U:\Projects | is-empty') -ne 'true') {
        throw 'Use a disposable test instance or an empty projects directory'
    }
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($seed))
    Invoke-ZedGuest "'$encoded' | decode base64 | save --raw $file"
    if (!(Test-ZedFile $seed)) { throw 'Fixture creation failed' }
    Open-ZedProject 'first'
    Send-ZedKeys 'ctrl-a,ctrl-c,ctrl-end,ctrl-v,x,ctrl-s'
    Start-Sleep -Milliseconds 500
    Save-ZedFrame 'edited'
    $report.editSave = Test-ZedFile "$seed$($seed)x"
    if (!$report.editSave) { throw 'Saved clipboard text mismatch' }
    Send-ZedKeys 'alt-f4' 1500
    $report.exited = !(Get-ZedProcesses 'zed')
    if (!$report.exited) { throw 'Zed did not exit' }
    Open-ZedProject 'reopen'
    Send-ZedKeys 'ctrl-end,y,ctrl-s'
    Start-Sleep -Milliseconds 500
    Save-ZedFrame 'reopened'
    $report.reopenSave = Test-ZedFile "$seed$($seed)xy"
    if (!$report.reopenSave) { throw 'Reopened text mismatch' }

    $report.windowsBefore = Get-ZedWindowCount
    Send-ZedKeys 'ctrl-shift-n' 1200
    Save-ZedFrame 'second'
    $report.windowsAfter = Get-ZedWindowCount
    if ($report.windowsAfter -gt $report.windowsBefore) { Send-ZedKeys 'alt-f4' 700 }
    $report.nuBefore = @(Get-ZedProcesses 'nu')
    Send-ZedKeys 'ctrl-grave_accent' 1200
    Save-ZedFrame 'terminal'
    $report.nuAfter = @(Get-ZedProcesses 'nu')
    if ($report.nuAfter.Count -gt $report.nuBefore.Count) { Send-ZedKeys 'ctrl-grave_accent' }
    Send-ZedKeys 'ctrl-alt-c' 3000
    Save-ZedFrame 'acp'
    $report.acp = @(Get-ZedProcesses 'codex-acp')
} catch {
    $report.failure = $_.Exception.Message
    throw
} finally {
    $report | ConvertTo-Json -Depth 6 | Set-Content "$dir\zed-gui.json"
}
