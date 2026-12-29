param(
    [string]$Keys,
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_.-]*$')][string]$Capture,
    [ValidateRange(80,30000)][int]$Delay = 240,
    [switch]$Ltsc,
    [switch]$Test
)
$ErrorActionPreference = 'Stop'
$dir = "$PSScriptRoot\..\dist\v2"
$port = 44214
if ($Test) { $dir += '\test'; $port++ }
if ($Ltsc) { $dir = "$PSScriptRoot\..\dist\ltsc"; $port = 44216 }
$vm = Get-Content "$dir\vm.json" -Raw | ConvertFrom-Json
$proc = Get-Process -Id $vm.pid
if ($proc.StartTime.Ticks -ne $vm.ticks -or $proc.Name -ne 'qemu-system-x86_64' -or
    $vm.args -notcontains "tcp:127.0.0.1:$port,server=on,wait=off") { throw 'No matching VM instance' }

if ($Keys) {
    $client = [Net.Sockets.TcpClient]::new('127.0.0.1',$port)
    try {
        $client.ReceiveTimeout = 5000
        $reader = [IO.StreamReader]::new($client.GetStream())
        $writer = [IO.StreamWriter]::new($client.GetStream())
        $writer.AutoFlush = $true
        function Invoke-QmpCommand($command) {
            $writer.WriteLine(($command | ConvertTo-Json -Depth 6 -Compress))
            do {
                $line = $reader.ReadLine()
                if (!$line) { throw 'Disconnected from QMP' }
                $reply = $line | ConvertFrom-Json
            } while ($reply.event)
            if ($reply.error) { throw $reply.error.desc }
        }
        if (!($reader.ReadLine() | ConvertFrom-Json).QMP) { throw 'Missing QMP greeting' }
        Invoke-QmpCommand @{execute='qmp_capabilities'}
        foreach ($chord in $Keys.Split(',')) {
            $codes = @($chord.Trim().Split('-') | ForEach-Object { @{type='qcode';data=$_} })
            Invoke-QmpCommand @{execute='send-key';arguments=@{keys=$codes;'hold-time'=45}}
            Start-Sleep -Milliseconds $Delay
        }
    } finally { $client.Dispose() }
}

if (!$Capture) { return }
if (!('CoreScanout' -as [type])) {
    Add-Type -ReferencedAssemblies System.Drawing.Common,System.Drawing.Primitives,System.Private.Windows.GdiPlus,System.Private.Windows.Core,System.Threading.Thread -TypeDefinition @"
using System;
using System.Text;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public static class CoreScanout {
    [DllImport("user32")] static extern IntPtr GetTopWindow(IntPtr h);
    [DllImport("user32")] static extern IntPtr GetWindow(IntPtr h,int flag);
    [DllImport("user32")] static extern int GetWindowThreadProcessId(IntPtr h,out int pid);
    [DllImport("user32",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h,StringBuilder cls,int len);
    [DllImport("user32")] static extern bool GetClientRect(IntPtr h,out Rectangle r);
    [DllImport("user32")] static extern bool ClientToScreen(IntPtr h,ref Point p);
    [DllImport("user32")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32")] static extern IntPtr GetDC(IntPtr h);
    [DllImport("user32")] static extern int ReleaseDC(IntPtr h,IntPtr dc);
    [DllImport("gdi32")] static extern uint GetPixel(IntPtr dc,int x,int y);
    [DllImport("user32",EntryPoint="GetWindowLongW")] static extern int GetWindowLong(IntPtr h,int index);
    [DllImport("user32")] static extern bool SetWindowPos(IntPtr h,IntPtr after,int x,int y,int w,int height,int flags);
    [DllImport("user32")] static extern IntPtr WindowFromPoint(Point p);
    [DllImport("user32")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);

    static Rectangle Bounds(IntPtr h) {
        var pt = new Point();
        if (!GetClientRect(h,out Rectangle r) || !ClientToScreen(h,ref pt) || r.Width<200 || r.Height<200)
            throw new Exception("Invalid scanout bounds");
        r.Location=pt;
        for(int y=r.Top;y<r.Bottom;y+=32)
            for(int x=r.Left;x<r.Right;x+=32)
                if(WindowFromPoint(new Point(x,y))!=h) throw new Exception("Obscured scanout");
        return r;
    }
    public static void Save(int expected,string path) {
        var previous=SetThreadDpiAwarenessContext((IntPtr)(-4));
        try {
            for(var h=GetTopWindow(IntPtr.Zero);h!=IntPtr.Zero;h=GetWindow(h,2)) {
                GetWindowThreadProcessId(h,out int pid);
                if(pid!=expected || !IsWindowVisible(h) || IsIconic(h)) continue;
                var cls=new StringBuilder(64);
                GetClassName(h,cls,64);
                if(cls.ToString()!="WINQ-Vulkan") continue;
                var wasTopmost=(GetWindowLong(h,-20) & 8)!=0;
                if(!SetWindowPos(h,new IntPtr(-1),16,16,0,0,0x11)) throw new Exception("Cannot raise scanout");
                try {
                    System.Threading.Thread.Sleep(100);
                    var r=Bounds(h);
                    // A flip-model window can expose stale desktop pixels to a
                    // screen copy. Compare the result with independent DC samples.
                    for(int attempt=0;attempt<3;attempt++) {
                        var samples=new uint[4];
                        var dc=GetDC(IntPtr.Zero);
                        try {
                            for(int i=0;i<4;i++)
                                samples[i]=GetPixel(dc,r.Left+(i%2==0?32:r.Width-32),r.Top+(i<2?32:r.Height-32));
                        } finally { ReleaseDC(IntPtr.Zero,dc); }
                        System.Threading.Thread.Sleep(120);
                        using(var image=new Bitmap(r.Width,r.Height,PixelFormat.Format24bppRgb)) {
                            using(var g=Graphics.FromImage(image)) g.CopyFromScreen(r.Location,Point.Empty,r.Size);
                            if(r!=Bounds(h)) throw new Exception("Scanout moved");
                            int matches=0;
                            for(int i=0;i<4;i++) {
                                var c=image.GetPixel(i%2==0?32:r.Width-32,i<2?32:r.Height-32);
                                if(samples[i]==(uint)(c.R | c.G<<8 | c.B<<16)) matches++;
                            }
                            if(matches<3) continue;
                            image.Save(path,ImageFormat.Png);
                            return;
                        }
                    }
                    throw new Exception("Inconsistent client pixels");
                } finally {
                    if(!wasTopmost) SetWindowPos(h,new IntPtr(-2),0,0,0,0,0x13);
                }
            }
            throw new Exception("No visible WINQ-Vulkan client");
        } finally { SetThreadDpiAwarenessContext(previous); }
    }
}
"@
}
if (!$Capture.EndsWith('.png')) { $Capture += '.png' }
$file = [IO.Path]::GetFullPath("$dir\$Capture")
[CoreScanout]::Save($vm.pid,$file)
$file
