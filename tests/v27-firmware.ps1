# Diskless WHPX lab. Review the desktop PNGs for EDK II and Boot Manager content.
# QMP drives the firmware menu. This does not test physical keyboard input.
param([ValidateRange(1,3)][int]$Down = 2)
. "$PSScriptRoot/../scripts/common.ps1"
$folder = "$out\v27\native-min"
$exe = "$folder\qemu-system-x86_64.exe"
$pin = Get-Content config/v27.json -Raw | ConvertFrom-Json
$build = Get-Content "$folder\build.json" -Raw | ConvertFrom-Json
if ($build.qemuCommit -ne $pin.qemu -or $build.rendererCommit -ne $pin.renderer -or
    (Get-FileHash "$folder\runtime.json").Hash -ne $build.runtimeSHA256) { throw 'Native release lock mismatch' }
$runtime = Get-Content "$folder\runtime.json" -Raw | ConvertFrom-Json
foreach ($file in $runtime) {
    if ($file.name -notmatch '^[\w.-]+\.(exe|dll)$' -or $file.name -match '^SDL' -or
        (Get-FileHash "$folder\$($file.name)").Hash -ne $file.Hash) { throw 'Native runtime mismatch' }
}
$run = "$out\v27\firmware-$([guid]::NewGuid().ToString('N'))"
CheckDirectory $run
Write-Host $run
Copy-Item -LiteralPath $code -Destination "$run\code.fd"
$hash = (Get-FileHash "$run\code.fd").Hash
if ($hash -ne '3C50FF1F61152D1D859C091714B2EB491FCABA53AEFDB6449714DE12CC31DFAE') {
    throw 'Expected the QEMU 11.2 x86_64 EDK II code image'
}

# Read the desktop, never the QMP framebuffer. A unique unobscured HWND is required.
Add-Type -ReferencedAssemblies System.Drawing.Common,System.Drawing.Primitives,System.Private.Windows.GdiPlus,System.Private.Windows.Core -TypeDefinition @"
using System;
using System.Text;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public static class FirmwareScreen {
    delegate bool Callback(IntPtr window, IntPtr data);
    [DllImport("user32")] static extern bool EnumWindows(Callback callback, IntPtr data);
    [DllImport("user32")] static extern int GetWindowThreadProcessId(IntPtr h, out int pid);
    [DllImport("user32")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder name, int count);
    [DllImport("user32")] static extern bool GetClientRect(IntPtr h, out Rectangle rect);
    [DllImport("user32")] static extern bool ClientToScreen(IntPtr h, ref Point p);
    [DllImport("user32")] static extern IntPtr WindowFromPoint(Point p);
    [DllImport("user32")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
    [DllImport("user32")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int height, uint flags);
    [DllImport("dwmapi")] static extern int DwmFlush();

    static IntPtr Find(int expected) {
        IntPtr window = IntPtr.Zero;
        int count = 0;
        bool ok = EnumWindows((h, _) => {
            GetWindowThreadProcessId(h, out int pid);
            if (pid == expected && IsWindowVisible(h)) { window = h; count++; }
            return true;
        }, IntPtr.Zero);
        var name = new StringBuilder(64);
        if (!ok || count != 1 || IsIconic(window) || GetClassName(window, name, 64) == 0 ||
            name.ToString() != "WINQ-Vulkan") throw new Exception("Expected one visible WINQ-Vulkan window");
        return window;
    }
    static Rectangle Client(IntPtr h) {
        Point p = Point.Empty;
        if (!GetClientRect(h, out Rectangle r) || !ClientToScreen(h, ref p) || r.Width < 200 || r.Height < 200)
            throw new Exception("Invalid client");
        r.Location = p;
        for (int y=r.Top; y<r.Bottom; y+=24)
            for (int x=r.Left; x<r.Right; x+=24)
                if (WindowFromPoint(new Point(x,y)) != h) throw new Exception("Obscured client");
        return r;
    }
    public static long Capture(int pid, long expected, string path) {
        var previous = SetThreadDpiAwarenessContext((IntPtr)(-4));
        if (previous == IntPtr.Zero) throw new Exception("DPI awareness failed");
        try {
            var h = Find(pid);
            if (expected != 0 && h.ToInt64() != expected) throw new Exception("Window replaced");
            if (expected == 0 && !SetWindowPos(h,(IntPtr)(-1),16,16,0,0,0x11))
                throw new Exception("Cannot raise test window");
            if (DwmFlush() != 0) throw new Exception("DWM unavailable");
            var r = Client(h);
            using (var image = new Bitmap(r.Width,r.Height,PixelFormat.Format24bppRgb)) {
                using (var g = Graphics.FromImage(image)) g.CopyFromScreen(r.Location,Point.Empty,r.Size);
                if (h != Find(pid) || r != Client(h)) throw new Exception("Client changed during capture");
                image.Save(path,ImageFormat.Png);
            }
            return h.ToInt64();
        } finally { SetThreadDpiAwarenessContext(previous); }
    }
}
"@

# Match the normal V2 stateless firmware path. No variable store or OS disk.
$launch = @('-nodefaults','-S','-machine','q35,usb=off','-accel','whpx','-cpu','host',
    '-smp','2','-m','1G','-vga','std','-display','win32-vulkan','-boot','menu=on,splash-time=12000',
    '-drive','if=pflash,unit=0,format=raw,readonly=on,file=code.fd','-L',"$folder\share",
    '-qmp','stdio','-d','guest_errors','-trace','enable=win32_vk_*,file=scanout.trace')
$report = [ordered]@{captureComplete=$false; visualVerdict='review-required'; physicalInputTested=$false
    qemuCommit=$pin.qemu; firmwareSHA256=$hash; runtimeSHA256=$build.runtimeSHA256
    args=$launch; hwnd=0L; host=@(); qmpKeys=@()}
$start = [Diagnostics.ProcessStartInfo]::new($exe)
$start.WorkingDirectory = $run
$start.UseShellExecute = $false
$start.CreateNoWindow = $true
$start.RedirectStandardInput = $start.RedirectStandardOutput = $start.RedirectStandardError = $true
foreach ($arg in $launch) { $start.ArgumentList.Add($arg) }
$start.Environment.Remove('WINQ_BLOB_VK') | Out-Null
$start.Environment.Remove('WINQ_BLOB_GL') | Out-Null

function Read-QmpReply {
    do {
        $line = $proc.StandardOutput.ReadLineAsync().WaitAsync([TimeSpan]::FromSeconds(10)).GetAwaiter().GetResult()
        if (!$line) { throw 'QMP disconnected' }
        Add-Content "$run\qmp.jsonl" $line
        $msg = $line | ConvertFrom-Json
    } while ($msg.event)
    if ($msg.error) { throw $msg.error.desc }
    $msg
}
function Invoke-QmpRequest($command, $parameters = @{}) {
    $json = @{execute=$command; arguments=$parameters} | ConvertTo-Json -Depth 5 -Compress
    $proc.StandardInput.WriteLine($json)
    $proc.StandardInput.Flush()
    $reply = Read-QmpReply
    if (!($reply.PSObject.Properties.Name -contains 'return')) { throw "Unexpected QMP reply to $command" }
}
function Send-MenuKey($key) {
    Invoke-QmpRequest 'send-key' @{keys=@(@{type='qcode';data=$key}); 'hold-time'=70}
    $report.qmpKeys += @{key=$key;ms=$clock.ElapsedMilliseconds}
}
function Save-HostFrame($name) {
    $report.hwnd = [FirmwareScreen]::Capture($proc.Id, $report.hwnd, "$run\$name.png")
    $report.host += @{hwnd=$report.hwnd;file="$name.png";ms=$clock.ElapsedMilliseconds;sha256=(Get-FileHash "$run\$name.png").Hash}
}
$proc = [Diagnostics.Process]::Start($start)
$errors = $proc.StandardError.ReadToEndAsync()
$report.pid = $proc.Id
try {
    if (!(Read-QmpReply).QMP) { throw 'Missing QMP greeting' }
    Invoke-QmpRequest 'qmp_capabilities'
    Invoke-QmpRequest 'cont'
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Start-Sleep -Milliseconds 4200
    Save-HostFrame 'boot'
    Send-MenuKey 'esc'
    Start-Sleep -Milliseconds 1800
    Save-HostFrame 'boot-options'
    # The diskless EDK II boot picker defaults to EFI Firmware Setup.
    Send-MenuKey 'ret'
    Start-Sleep -Milliseconds 1200
    Save-HostFrame 'front-page'
    foreach ($i in 1..$Down) {
        Send-MenuKey 'down'
        Start-Sleep -Milliseconds 300
    }
    Save-HostFrame 'selection'
    Send-MenuKey 'ret'
    Start-Sleep -Milliseconds 1200
    Save-HostFrame 'boot-manager'
    $report.modules = @((Get-Process -Id $proc.Id).Modules.ModuleName)
    Invoke-QmpRequest 'quit'
    if (!$proc.WaitForExit(10000) -or $proc.ExitCode -ne 0) { throw 'QEMU did not exit cleanly' }
    if (!$report.modules -or $report.modules -match '^SDL.*\.dll$') { throw 'SDL exclusion check failed' }
    if (@($report.host.sha256 | Sort-Object -Unique).Count -ne 5) { throw 'No visible menu transition' }
    $report.captureComplete = $true
} catch {
    $report.failure = $_.Exception.Message
    throw
} finally {
    if (!$proc.HasExited) {
        $proc.Kill()
        $proc.WaitForExit()
        $report.forcedStop = $true
    }
    $report.exitCode = $proc.ExitCode
    $errors.GetAwaiter().GetResult() | Set-Content "$run\qemu.err"
    $report | ConvertTo-Json -Depth 6 | Set-Content "$run\firmware.json"
    $proc.Dispose()
}
