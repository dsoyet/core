param([int]$CapturePid, [long]$ExpectedHwnd, [string]$PngFile)
$ErrorActionPreference = 'Stop'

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

if ($CapturePid) {
    [FirmwareScreen]::Capture($CapturePid, $ExpectedHwnd, $PngFile)
}
