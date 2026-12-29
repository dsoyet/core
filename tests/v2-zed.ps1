param([switch]$Test)
if (!$Test) { throw 'Run only in a fresh V2 lab' }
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
    $timer = [Diagnostics.Stopwatch]::StartNew()
    Send-ZedKeys 'alt-f2,z' 450
    foreach ($i in 1..10) {
        $app = @(Get-ZedProcesses 'zed')
        if ($app.Count) { break }
        Start-Sleep -Milliseconds 500
    }
    $report["${phase}ProcessMs"] = $timer.ElapsedMilliseconds
    Start-Sleep -Seconds 4
    Save-ZedFrame "$phase-project"
    $report[$phase] = @(Get-ZedProcesses 'zed')
    if (!$report[$phase].Count) { throw 'Zed did not remain running' }
    # This directory was verified empty and now contains only our fixture.
    if ($phase -eq 'first' -and $empty) {
        Send-ZedKeys 'ret' 1200
        Save-ZedFrame 'trusted'
    }
    Send-ZedKeys 'ctrl-p' 500
    Send-ZedKeys (($stem.ToCharArray() -join ',') + ',dot,t,x,t') 150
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
    $empty = (Invoke-ZedGuest 'ls -a U:\Projects | is-empty') -eq 'true'
    if (!$empty) { throw 'Requires a fresh lab with empty Projects' }
    $monitor = Start-Job -FilePath "$PSScriptRoot/engines.ps1" -ArgumentList $vm.pid,60
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($seed))
    Invoke-ZedGuest "echo '$encoded' | decode base64 | save --raw $file"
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
    Send-ZedKeys 'ctrl-home,end,y,ctrl-s'
    Start-Sleep -Milliseconds 500
    Save-ZedFrame 'reopened'
    $report.reopenSave = Test-ZedFile "$seed$($seed)xy"
    if (!$report.reopenSave) { throw 'Reopened text mismatch' }

    $report.windowsBefore = Get-ZedWindowCount
    Send-ZedKeys 'ctrl-shift-n' 1200
    Save-ZedFrame 'second'
    $report.windowsAfter = Get-ZedWindowCount
    if ($report.windowsAfter -gt $report.windowsBefore) {
        Send-ZedKeys 'alt-f4' 900
        # Closing the new window can leave the desktop in front. Select the
        # project ahead of the minimized maintenance console in a clean lab.
        Send-ZedKeys 'alt-f2' 400
        Save-ZedFrame 'windows'
        Send-ZedKeys 'up,up,ret' 350
        $last = Invoke-ZedGuest 'open --raw U:\shell.log | lines | last'
        $report.switched = $last -match 'switch target=(\S+) accepted=true foreground=\1$'
    }
    $report.nuBefore = @(Get-ZedProcesses 'nu')
    Send-ZedKeys 'ctrl-grave_accent' 1200
    $report.nuAfter = @(Get-ZedProcesses 'nu')
    if ($report.nuAfter.Count -gt $report.nuBefore.Count) {
        $options = @('-F','none','-P',"$port",'-o','BatchMode=yes','-o','StrictHostKeyChecking=yes',
            '-o',"UserKnownHostsFile=$($vm.run)\known_hosts")
        scp.exe @options "$PSScriptRoot/v2-git.nu" 'Administrator@127.0.0.1:U:/Projects/g.nu'
        if ($LASTEXITCODE) { throw 'Git test upload failed' }
        Invoke-ZedGuest 'mkdir U:\Projects\gitlab'
        Send-ZedKeys 'n,u,spc,g,dot,n,u,spc,g,i,t,l,a,b,ret' 150
        Start-Sleep -Seconds 3
        Save-ZedFrame 'terminal'
        $report.git = (Invoke-ZedGuest 'open --raw U:\Projects\gitlab\work\test.txt | encode base64') -eq
            [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('中文开发'))
        Send-ZedKeys 'ctrl-grave_accent'
    }
    Send-ZedKeys 'ctrl-alt-c' 3000
    Save-ZedFrame 'acp'
    $report.acp = @(Get-ZedProcesses 'codex-acp')
    $scan = uv run tests/v2-dev.py -Port $port -KnownHosts "$($vm.run)\known_hosts" -Only modules | ConvertFrom-Json
    $modules = ($scan.modules | Where-Object name -eq 'zed.exe').modules
    $report.modules = @($modules | Where-Object { $_ -match '^(?:dwrite|d3d|dxgi|dxvk|vulkan|venera_|mmdevapi|msdmo|uiautomationcore)' })
    if ($modules -notcontains 'dxvk_d3d11.dll' -or $modules -notcontains 'venera_vulkan_virtio.dll' -or
        $modules -notcontains 'dwrite.dll') { throw 'Zed rendering path not confirmed' }
    if (!$report.git -or !$report.acp.Count -or !$report.switched -or $report.windowsAfter -le $report.windowsBefore) {
        throw 'Missing terminal, ACP or second window'
    }
    $report.automatedChecks = $true
} catch {
    $report.failure = $_.Exception.Message
    throw
} finally {
    if ($monitor) {
        Stop-Job $monitor
        $samples = @(Receive-Job $monitor | Where-Object engine -like '*engtype_3D')
        Remove-Job $monitor
        $report.host3dPeakPercent = ($samples | Measure-Object percent -Maximum).Maximum
        $report.host3dActiveSamples = $samples.Count
    }
    $report | ConvertTo-Json -Depth 6 | Set-Content "$dir\zed-gui.json"
}
