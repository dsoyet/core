# Run against an isolated, already booted V2.6 native-min lab. Keep both
# quarter points of the host client unobscured. No host input is synthesized.
param([ValidateRange(1,86400)][int]$Seconds = 7200, [switch]$Etw, [switch]$Diagnostics,
      [ValidateSet(512,768)][int]$CanvasWidth = 512)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$vm = Get-Content "$root\dist\v2\test\vm.json" -Raw | ConvertFrom-Json
$qemu = Get-Process -Id $vm.pid
$variant = if ($Diagnostics) { 'diagnostics' } else { 'native-min' }
if ($qemu.StartTime.Ticks -ne $vm.ticks -or
    $qemu.Path -ne "$root\dist\v27\$variant\qemu-system-x86_64.exe" -or
    $vm.run -notmatch ('^' + [regex]::Escape("$root\dist\v2\test\") + 'build-[a-f0-9]{32}\\lab\\[a-f0-9]{32}$') -or
    $vm.args -notcontains 'if=none,id=os,format=qcow2,file=run.qcow2' -or
    $vm.args -notcontains "if=none,id=data,format=qcow2,file=$($vm.run)\data.qcow2" -or
    $vm.args -notcontains 'win32-vulkan' -or $vm.args -notcontains 'user,id=net0,hostfwd=tcp:127.0.0.1:2213-:22') {
    throw 'Expected an active native-min V2 lab with disposable OS and data disks'
}
$dir = (New-Item -ItemType Directory "$($vm.run)\soak-$([guid]::NewGuid().ToString('N'))").FullName
Write-Host $dir
$ssh = @('-F','none','-p','2213','-o','BatchMode=yes','-o','ConnectTimeout=5',
    '-o','ServerAliveInterval=10','-o','ServerAliveCountMax=3','-o','StrictHostKeyChecking=yes',
    '-o',"UserKnownHostsFile=$($vm.run)\known_hosts",'-o','PreferredAuthentications=publickey')
$target = 'Administrator@127.0.0.1'
function Invoke-SoakGuest([string]$command) {
    $lines = ssh.exe @ssh $target $command
    if ($LASTEXITCODE) { throw 'Guest SSH query failed' }
    $lines
}
function Start-SoakEtw {
    $probe = "$root\dist\v27\v27-etw.exe"
    $id = Split-Path $vm.run -Leaf
    $name = "v27-etw-$id"
    $options = @($ssh)
    $options[2] = '-P'
    if ((Invoke-SoakGuest 'ls C:\Core | where name =~ "v27-etw" | is-empty') -ne 'true') {
        throw 'Expected a fresh lab without any ETW probe files'
    }
    $id | Set-Content "$dir\$name.lab" -NoNewline -Encoding ascii
    scp.exe @options $probe "$dir\$name.lab" "$($target):C:/Core/"
    if ($LASTEXITCODE) { throw 'Cannot deploy guest memory probe' }
    $duration = [Math]::Min($Seconds + 180,86400)
    $script:etwName = $name
    $script:etwClock = [Diagnostics.Stopwatch]::StartNew()
    $script:etwWorker = Start-Process ssh.exe -WindowStyle Hidden -PassThru -ArgumentList (
        $ssh + @($target,'C:\Core\v27-etw.exe',"$duration",$id)) -RedirectStandardOutput "$dir\memory.jsonl" -RedirectStandardError "$dir\memory.err"
    if ($etwWorker.WaitForExit(1500)) { throw 'Venera memory probe exited at startup' }
}
function Stop-SoakEtw {
    if (!$etwWorker.HasExited) {
        $null = Invoke-SoakGuest ('"stop" | save C:\Core\' + $etwName + '.stop')
        if (!$etwWorker.WaitForExit(15000)) { throw 'ETW session did not stop' }
    }
    $report.memoryExit = $etwWorker.ExitCode
    $report.memorySummary = Get-Content "$dir\memory.jsonl" -Tail 1 | ConvertFrom-Json
    if ($report.memorySummary.type -ne 'summary' -or $report.memoryExit -ne 0) {
        throw 'Missing or incomplete guest memory events'
    }
}
function Get-SoakChromium {
    Invoke-SoakGuest "ps -l | where name =~ '(?i)^chrome\.exe$' | select pid session_id | to json -r" | ConvertFrom-Json
}
function Get-SoakListener {
    Invoke-SoakGuest 'netstat.exe -ano -p TCP' | Where-Object { $_ -match '^\s*TCP\s+\S+:9222\s+\S+\s+LISTENING' }
}
function Start-SoakBrowser {
    if (Get-NetTCPConnection -LocalPort 9223 -State Listen -ErrorAction Ignore) { throw 'Host CDP port already in use' }
    if (@(Get-SoakChromium).Count -or @(Get-SoakListener).Count) { throw 'Chromium or CDP already active, leaving it untouched' }
    # Use the restricted GUI launcher. QMP is setup only and supplies no input evidence.
    & "$PSScriptRoot\v2-window.ps1" -Test -Keys 'ctrl-alt-spc,b' -Delay 500
    $wait = [Diagnostics.Stopwatch]::StartNew()
    do {
        $listeners = @(Get-SoakListener)
        if ($listeners.Count) { break }
        Start-Sleep -Milliseconds 400
    } while ($wait.Elapsed.TotalSeconds -lt 45)
    if ($listeners.Count -ne 1 -or $listeners[0] -notmatch '^\s*TCP\s+127\.0\.0\.1:9222\s+\S+\s+LISTENING\s+(\d+)\s*$') {
        throw 'Expected one guest loopback CDP listener'
    }
    $report.browserPid = [int]$Matches[1]
    if (!(Get-SoakChromium | Where-Object { $_.pid -eq $report.browserPid -and $_.session_id -eq 1 })) {
        throw 'CDP listener is not a local GUI Chromium process'
    }
}
function Invoke-SoakCdp([string]$method, $params = @{}, [string]$session) {
    $msg = @{id=(++$script:seq);method=$method;params=$params}
    if ($session) { $msg.sessionId = $session }
    # Account for cold profile initialization separately from live rendering.
    # Never retry a command, including target creation and navigation.
    $startup = $null -eq $watch
    $budgetMs = if ($startup) { 60000 } else { 15000 }
    $timeout = [Threading.CancellationTokenSource]::new($budgetMs)
    $latency = [Diagnostics.Stopwatch]::StartNew()
    $ok = $false
    try {
        $json = $msg | ConvertTo-Json -Compress -Depth 6
        $data = [ArraySegment[byte]]::new([Text.Encoding]::UTF8.GetBytes($json))
        $null = $ws.SendAsync($data, 'Text', $true, $timeout.Token).GetAwaiter().GetResult()
        do {
            $length = 0
            do {
                $part = [ArraySegment[byte]]::new($buffer, $length, $buffer.Length - $length)
                $chunk = $ws.ReceiveAsync($part, $timeout.Token).GetAwaiter().GetResult()
                if ($chunk.MessageType -ne 'Text') { throw "CDP disconnected during $method" }
                $length += $chunk.Count
                if ($length -ge $buffer.Length) { throw "Excessive CDP message during $method" }
            } until ($chunk.EndOfMessage)
            $reply = [Text.Encoding]::UTF8.GetString($buffer, 0, $length) | ConvertFrom-Json -AsHashtable
        } until ($reply.id -eq $msg.id)
        if ($reply.error) { throw "$method failed, $($reply.error.message)" }
        $ok = $true
        $reply.result
    } catch {
        throw "CDP $method after $($latency.ElapsedMilliseconds) ms, $($_.Exception.Message)"
    } finally {
        $timeout.Dispose()
        if ($startup -or !$ok -or $latency.ElapsedMilliseconds -ge 1000) {
            @{method=$method;startup=$startup;elapsedMs=$latency.ElapsedMilliseconds;ok=$ok} |
                ConvertTo-Json -Compress | Add-Content "$dir\cdp.jsonl"
        }
    }
}
function Invoke-SoakPage($session, $expression) {
    $response = Invoke-SoakCdp 'Runtime.evaluate' @{expression=$expression;awaitPromise=$true;returnByValue=$true} $session
    if ($response.exceptionDetails) { throw "WebGL2 page failed, $($response.exceptionDetails.exception.description)" }
    $response.result.value
}
function Assert-SoakRenderer([string]$renderer) {
    if ($renderer -notmatch 'ANGLE .*VirtIO.*Venera.*Direct3D11' -or
        $renderer -match 'swiftshader|warp\b|llvmpipe|basic render|software') {
        throw "Expected Venera hardware WebGL2, got '$renderer'"
    }
}
function Get-SoakGpu {
    $info = Invoke-SoakCdp 'SystemInfo.getInfo'
    if ($info.commandLine -notmatch '--user-data-dir="?U:\\Chromium(?:"|\s|$)' -or
        $info.commandLine -match '--(?:no-sandbox|disable-\S*sandbox|ignore-certificate-errors|enable-unsafe-webgpu|allow-third-party-modules)' -or
        !$info.gpu.auxAttributes.sandboxed -or $info.gpu.featureStatus.webgl -ne 'enabled' -or
        $info.gpu.featureStatus.gpu_compositing -ne 'enabled') { throw 'Unexpected profile, security or GPU settings' }
    $renderer = $info.gpu.auxAttributes.glRenderer
    Assert-SoakRenderer $renderer
    $gpu = @((Invoke-SoakCdp 'SystemInfo.getProcessInfo').processInfo | Where-Object type -eq GPU)
    if ($gpu.Count -ne 1) { throw 'Expected one sandboxed GPU process' }
    @{pid=$gpu[0].id;renderer=$renderer;sandboxed=$true}
}
function New-SoakWindow([int]$index) {
    $url = 'file:///C:/Core/apps/browser-test.html?soak' + $index
    $id = (Invoke-SoakCdp 'Target.createTarget' @{url='about:blank';newWindow=$true}).targetId
    $session = (Invoke-SoakCdp 'Target.attachToTarget' @{targetId=$id;flatten=$true}).sessionId
    $window = Invoke-SoakCdp 'Browser.getWindowForTarget' @{targetId=$id}
    $nav = Invoke-SoakCdp 'Page.navigate' @{url=$url} $session
    if ($nav.errorText) { throw $nav.errorText }
    $wait = [Diagnostics.Stopwatch]::StartNew()
    while ((Invoke-SoakCdp 'Page.getFrameTree' @{} $session).frameTree.frame.url -ne $url -or
           !(Invoke-SoakPage $session 'typeof animate === "function" && document.readyState === "complete"')) {
        if ($wait.Elapsed.TotalSeconds -ge 15) { throw 'Missing local WebGL2 test page' }
        Start-Sleep -Milliseconds 150
    }
    $area = Invoke-SoakPage $session '({w:Math.floor(screen.availWidth/2),h:screen.availHeight})'
    if ($window.bounds.windowState -ne 'normal') {
        $null = Invoke-SoakCdp 'Browser.setWindowBounds' @{windowId=$window.windowId;bounds=@{windowState='normal'}}
    }
    $tile = @{left=$index*$area.w;top=0;width=$area.w;height=$area.h}
    $null = Invoke-SoakCdp 'Browser.setWindowBounds' @{windowId=$window.windowId;bounds=$tile}
    # Distinct palettes disambiguate the two actual guest windows on the host.
    if ($index) { $null = Invoke-SoakPage $session 'colors.splice(0,2,[0,1,0,1],[1,1,0,1])' }
    if ($CanvasWidth -ne 512) { $null = Invoke-SoakPage $session "canvas.width=$CanvasWidth" }
    $proof = Invoke-SoakPage $session 'animate("webgl2")'
    Assert-SoakRenderer $proof.renderer
    $size = Invoke-SoakPage $session '((gl)=>[gl.drawingBufferWidth,gl.drawingBufferHeight])(canvas.getContext("webgl2"))'
    if ($size.Count -ne 2 -or $size[0] -ne $CanvasWidth -or $size[1] -ne 512) { throw 'WebGL2 buffer size mismatch' }
    @{window=$window.windowId;session=$session;bounds=$tile;renderer=$proof.renderer;frames=0;size=$size;readbacks=0}
}

# Read physical desktop pixels only. Leave z-order, position, focus and input untouched.
if (!('SoakPixels' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class SoakPixels {
    struct Point { public int x, y; }
    struct Rect { public int l, t, w, h; }
    [DllImport("user32")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
    [DllImport("user32",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder name, int n);
    [DllImport("user32")] static extern int GetWindowThreadProcessId(IntPtr h, out int pid);
    [DllImport("user32")] static extern bool GetClientRect(IntPtr h, out Rect r);
    [DllImport("user32")] static extern bool ClientToScreen(IntPtr h, ref Point p);
    [DllImport("user32")] static extern IntPtr WindowFromPoint(Point pt);
    [DllImport("user32")] static extern IntPtr GetDC(IntPtr h);
    [DllImport("user32")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
    [DllImport("gdi32")] static extern uint GetPixel(IntPtr dc, int x, int y);
    static string Read(IntPtr h, IntPtr dc, int x, int y) {
        var p = new Point{x=x, y=y};
        if (!ClientToScreen(h, ref p) || WindowFromPoint(p)!=h)
            throw new Exception("Obscured Vulkan scanout");
        uint c = GetPixel(dc,p.x,p.y);
        if (c==0xffffffff) throw new Exception("Host pixel unavailable");
        return ((c&255)<<16 | (c&65280) | c>>16).ToString("x6");
    }
    public static string Pair(IntPtr h, int expected) {
        var previous=SetThreadDpiAwarenessContext((IntPtr)(-4));
        var dc=GetDC(IntPtr.Zero);
        try {
            var name=new StringBuilder(64);
            GetWindowThreadProcessId(h,out int pid);
            GetClassName(h,name,64);
            if(pid!=expected || name.ToString()!="WINQ-Vulkan" || !GetClientRect(h,out Rect r) || r.w<200 || r.h<200)
                throw new Exception("Missing expected native Vulkan window");
            return Read(h,dc,r.w/4,r.h/2) + "/" + Read(h,dc,3*r.w/4,r.h/2);
        } finally {
            ReleaseDC(IntPtr.Zero,dc);
            SetThreadDpiAwarenessContext(previous);
        }
    }
}
"@
}

function Assert-SoakIsolation {
    if ($qemu.HasExited) { throw 'Native QEMU exited' }
    if (Get-Process qemu-system-x86_64 -ErrorAction Ignore | Where-Object Id -ne $vm.pid) {
        throw 'Another QEMU instance started during exclusive display sampling'
    }
}
function Measure-Soak {
    $sample = [ordered]@{utc=[datetime]::UtcNow;elapsedMs=$watch.ElapsedMilliseconds;hostRGB=@();guest=@()}
    try {
        Assert-SoakIsolation
        $sample.qemuAgeMs = [long]($sample.utc - $qemu.StartTime.ToUniversalTime()).TotalMilliseconds
        $sample.gpu = Get-SoakGpu
        if ($sample.gpu.pid -ne $report.gpu.pid) { throw 'Chromium GPU process changed' }
        foreach ($i in 1..14) {
            $sample.hostRGB += [SoakPixels]::Pair($hwnd, $vm.pid)
            Start-Sleep -Milliseconds 120
        }
        $sample.engines = @(& "$PSScriptRoot\engines.ps1" -Target $vm.pid -Seconds 2)
        foreach ($page in $pages) {
            $state = Invoke-SoakPage $page.session @"
(() => {
    const samples = proof.samples.splice(0);
    const correct = samples.every(s => s.corner.join() === "0,0,0,255" &&
        s.center.join() === colors[s.i].map(c => c * 255).join());
    return {frames:proof.frames, error:proof.error, visible:!document.hidden,
            states:[...new Set(samples.map(s => s.i))], correct, readbacks:samples.length};
})()
"@
            $sample.guest += $state
            if (!$state.correct) { throw "Incorrect WebGL2 pixels on window $($page.window)" }
            $page.readbacks += $state.readbacks
            if (!$state.visible -or $state.error -or $state.frames -le $page.frames -or $state.states.Count -ne 2) {
                throw "WebGL2 stopped or context lost on window $($page.window)"
            }
            $page.frames = $state.frames
        }
        if (!($sample.hostRGB -match '^ff0000/') -or !($sample.hostRGB -match '^0000ff/') -or
            !($sample.hostRGB -match '/00ff00$') -or !($sample.hostRGB -match '/ffff00$')) {
            throw 'Missing two distinct animated palettes on host scanout'
        }
        if (!($sample.engines | Where-Object { $_.engine -like "pid_$($vm.pid)_*engtype_3d" -and $_.percent -gt 0 })) {
            throw 'Missing QEMU 3D engine activity'
        }
        $report.checkpoints++
    } finally {
        $sample | ConvertTo-Json -Compress -Depth 7 | Add-Content "$dir\samples.jsonl"
    }
}

$report = [ordered]@{passed=$false;requestedSeconds=$Seconds;qemu=$vm.pid;checkpoints=0;launch='QMP shell shortcut';inputTest=$false}
$hwnd = $qemu.MainWindowHandle
$report.hwnd = $hwnd.ToInt64()
$ws = [Net.WebSockets.ClientWebSocket]::new()
$buffer = [byte[]]::new(1048576)
$script:seq = 0
$tunnel = $null
$owned = $false
$etwWorker = $null
$watch = $null
try {
    $null = [SoakPixels]::Pair($hwnd,$vm.pid)
    Assert-SoakIsolation
    $report.variant = $variant
    if ($Diagnostics) { $report.diagnostics = $vm.diagnostics }
    $report.rendererSha256 = (Get-FileHash "$root\dist\v27\$variant\libvirglrenderer-1.dll").Hash
    if ($Etw) { Start-SoakEtw }
    Start-SoakBrowser
    $forward = @('-N','-o','ExitOnForwardFailure=yes','-L','127.0.0.1:9223:127.0.0.1:9222')
    $tunnel = Start-Process ssh.exe -ArgumentList ($ssh + $forward + $target) -WindowStyle Hidden -PassThru -RedirectStandardError "$dir\ssh.log"
    foreach ($i in 1..20) {
        if ($tunnel.WaitForExit(200)) { throw 'SSH tunnel failed' }
        $socket = Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort 9223 -State Listen -OwningProcess $tunnel.Id -ErrorAction Ignore
        if ($socket) { break }
    }
    if (!$socket) { throw 'SSH loopback forwarding unavailable' }
    $version = Invoke-RestMethod 'http://127.0.0.1:9223/json/version' -NoProxy -TimeoutSec 5 -MaximumRedirection 0
    $path = ([uri]$version.webSocketDebuggerUrl).AbsolutePath
    if ($path -notmatch '^/devtools/browser/[\w-]+$') { throw 'Unexpected CDP endpoint' }
    $timeout = [Threading.CancellationTokenSource]::new(5000)
    try {
        $null = $ws.ConnectAsync("ws://127.0.0.1:9223$path", $timeout.Token).GetAwaiter().GetResult()
    } finally { $timeout.Dispose() }
    $report.product = (Invoke-SoakCdp 'Browser.getVersion').product
    $pin = Get-Content "$root\config\v2-chromium.json" -Raw | ConvertFrom-Json
    if ($report.product -ne "Chrome/$($pin.version)") { throw 'Unexpected Chromium build' }
    $owned = $true
    $report.gpu = Get-SoakGpu
    $pages = @(New-SoakWindow 0; New-SoakWindow 1)
    $report.windows = $pages
    if ($pages.Count -ne 2 -or $pages[0].window -eq $pages[1].window) { throw 'Expected two Chromium windows' }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    if ($Etw) { $report.memoryLeadMs = $etwClock.ElapsedMilliseconds }
    while ($true) {
        $last = $watch.Elapsed.TotalSeconds -ge $Seconds
        Measure-Soak
        if ($last) { break }
        $delay = [Math]::Min(60.0, $Seconds - $watch.Elapsed.TotalSeconds)
        $next = $watch.Elapsed.TotalSeconds + $delay
        while (($left = $next - $watch.Elapsed.TotalSeconds) -gt 0) {
            Start-Sleep -Seconds ([Math]::Min(3.0, $left))
            Assert-SoakIsolation
        }
    }
    $watch.Stop()
    $null = Invoke-SoakCdp 'Browser.close'
    $owned = $false
    foreach ($i in 1..10) {
        if (!@(Get-SoakChromium).Count) { $report.passed=$true; break }
        Start-Sleep -Milliseconds 500
    }
    if (!$report.passed) { throw 'Chromium processes remain after shutdown' }
} catch {
    $report.failure = $_.Exception.Message
    throw
} finally {
    if ($watch) { $report.durationMs = $watch.ElapsedMilliseconds }
    if ($owned -and $ws.State -eq 'Open') {
        try { $null = Invoke-SoakCdp 'Browser.close' } catch { $report.closeError = $_.Exception.Message }
    }
    $ws.Dispose()
    if ($tunnel -and !$tunnel.HasExited) { $tunnel.Kill() }
    if ($etwWorker) {
        try { Stop-SoakEtw } catch { $report.memoryFailure = $_.Exception.Message }
    }
    $report | ConvertTo-Json -Depth 7 | Set-Content "$dir\soak.json"
    if ($report.memoryFailure -and !$report.failure) { throw $report.memoryFailure }
}
