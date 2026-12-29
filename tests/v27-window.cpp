// cl /nologo /O1 /MT /EHsc /std:c++17 tests/v27-window.cpp /Fodist/ /Fedist/v27-window.exe user32.lib gdi32.lib dwmapi.lib
// v27-window.exe QEMU_PID [cycles [zoom]] on a stationary desktop. No keyboard or mouse injection.
#define NOMINMAX
#include <windows.h>
#include <dwmapi.h>
#include <algorithm>
#include <array>
#include <charconv>
#include <cstdio>
#include <cstring>
#include <cwchar>

static DWORD pid;
static HANDLE process;
static HWND window;
static int visible, checks, resized, minimized, restored, entered, exited, sampled;
static int minMatch = 100, nonBlack;
static const char* stage = "target";
static RECT initial, monitor, observed;
static bool changed;
static RECT zoomBounds;
static bool maximized, zoomFull, returnedMaximized, restoredNormal;

static void require(bool condition, const char* failure) {
    if (!condition) throw failure;
}

static DWORD number(const char* text) {
    DWORD value = 0;
    auto end = text + strlen(text);
    auto parsed = std::from_chars(text, end, value);
    require(parsed.ec == std::errc{} && parsed.ptr == end && value, "invalid-argument");
    return value;
}

static BOOL CALLBACK collect(HWND h, LPARAM data) {
    DWORD owner = 0;
    GetWindowThreadProcessId(h, &owner);
    if (owner == pid && IsWindowVisible(h)) {
        // ConPTY may mark its zero-area message proxy as WS_VISIBLE.
        RECT bounds{};
        wchar_t name[64];
        if (GetWindowRect(h, &bounds) && IsRectEmpty(&bounds) &&
            GetClassNameW(h, name, _countof(name)) &&
            !wcscmp(name, L"PseudoConsoleWindow")) {
            return TRUE;
        }
        ++visible;
        *reinterpret_cast<HWND*>(data) = h;
    }
    return TRUE;
}

static void checkWindow() {
    require(WaitForSingleObject(process, 0) == WAIT_TIMEOUT, "process-exited");
    HWND found = nullptr;
    visible = 0;
    wchar_t name[64];
    require(EnumWindows(collect, reinterpret_cast<LPARAM>(&found)) && visible == 1, "visible-count");
    require(GetClassNameW(found, name, _countof(name)) && !wcscmp(name, L"WINQ-Vulkan"), "wrong-class");
    require(!window || found == window, "hwnd-changed");
    window = found;
    require(GetWindowRect(window, &observed), "bounds");
    ++checks;
}

static bool focused() {
    GUITHREADINFO gui{};
    gui.cbSize = sizeof(gui);
    return GetForegroundWindow() == window && GetGUIThreadInfo(0, &gui) &&
           gui.hwndActive == window && gui.hwndFocus == window;
}

static bool popup() {
    return (GetWindowLongW(window, GWL_STYLE) & WS_POPUP) != 0;
}

// Wait for a single asynchronous transition. Never reissue a failed action.
static void waitFor(const RECT& bounds, bool full = false, bool iconic = false) {
    auto end = GetTickCount64() + 3000;
    do {
        checkWindow();
        if (iconic) {
            auto foreground = GetForegroundWindow();
            if (IsIconic(window) && foreground && foreground != window) return;
        } else if (!IsIconic(window) && popup() == full && EqualRect(&observed, &bounds) && focused()) {
            return;
        }
        Sleep(20);
    } while (GetTickCount64() < end);
    throw "transition-timeout";
}

constexpr int cols = 33, rows = 21;
using Grid = std::array<DWORD, cols * rows>;
static Grid reference;

// Copy the real desktop into a top-down DIB once per check. The guest image scales
// over the whole client, so compare normalized sample positions across sizes.
static void sample(const RECT& bounds, bool full = false) {
    Sleep(380);
    require(SUCCEEDED(DwmFlush()), "composition");
    checkWindow();
    require(focused() && !IsIconic(window) && EqualRect(&observed, &bounds), "unstable-window");
    RECT client{};
    POINT p{};
    require(GetClientRect(window, &client) && ClientToScreen(window, &p), "client");
    int w = client.right, h = client.bottom;
    require(w > cols && h > rows, "small-client");
    OffsetRect(&client, p.x, p.y);
    require(!full || EqualRect(&client, &monitor), "fullscreen-client");
    for (int y = 0; y < rows; ++y) {
        for (int x = 0; x < cols; ++x) {
            POINT q{p.x + (2*x+1)*w/(2*cols), p.y + (2*y+1)*h/(2*rows)};
            require(GetAncestor(WindowFromPoint(q), GA_ROOT) == window, "obscured");
        }
    }
    BITMAPINFO bi{};
    bi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bi.bmiHeader.biWidth = w;
    bi.bmiHeader.biHeight = -h;
    bi.bmiHeader.biPlanes = 1;
    bi.bmiHeader.biBitCount = 32;
    void* bits = nullptr;
    HDC screen = GetDC(nullptr);
    require(screen != nullptr, "desktop-dc");
    HDC dc = CreateCompatibleDC(screen);
    HBITMAP bmp = CreateDIBSection(screen, &bi, DIB_RGB_COLORS, &bits, nullptr, 0);
    HGDIOBJ old = dc && bmp ? SelectObject(dc, bmp) : nullptr;
    bool ok = old && bits && BitBlt(dc, 0, 0, w, h, screen, p.x, p.y, SRCCOPY | CAPTUREBLT) && GdiFlush();
    Grid pixels{};
    if (ok) {
        for (int i = 0; i < cols * rows; ++i) {
            int x = (2*(i%cols)+1)*w/(2*cols), y = (2*(i/cols)+1)*h/(2*rows);
            pixels[i] = static_cast<DWORD*>(bits)[y*w+x] & 0xffffff;
        }
    }
    if (old) SelectObject(dc, old);
    if (bmp) DeleteObject(bmp);
    if (dc) DeleteDC(dc);
    ReleaseDC(nullptr, screen);
    require(ok, "capture");
    checkWindow();
    require(EqualRect(&observed, &bounds) && focused(), "capture-moved");
    if (!sampled) reference = pixels;
    int matches = 0;
    nonBlack = 0;
    for (int i = 0; i < cols * rows; ++i) {
        int diff = 0;
        for (int shift : {0, 8, 16}) {
            int a = (pixels[i] >> shift) & 255, b = (reference[i] >> shift) & 255;
            diff = std::max(diff, abs(a-b));
        }
        if (pixels[i]) ++nonBlack;
        if (diff <= 12) ++matches;
    }
    ++sampled;
    minMatch = std::min(minMatch, matches * 100 / (cols * rows));
    require(nonBlack > 0, "black-frame");
    require(minMatch >= 90, "pixel-mismatch");
}

static void moveTo(const RECT& r) {
    checkWindow();
    require(SetWindowPos(window, nullptr, r.left, r.top, r.right-r.left, r.bottom-r.top,
                         SWP_NOZORDER | SWP_NOACTIVATE | SWP_ASYNCWINDOWPOS), "position");
    changed = true;
    waitFor(r);
    sample(r);
}

static RECT normalPosition(bool zoomed) {
    WINDOWPLACEMENT wp{};
    wp.length = sizeof(wp);
    require(GetWindowPlacement(window, &wp), "placement");
    const UINT expected = zoomed ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL;
    require(!popup() && !IsIconic(window) && (IsZoomed(window) != FALSE) == zoomed &&
            wp.showCmd == expected, "placement-state");
    // WINDOWPLACEMENT uses workspace coordinates, GetWindowRect uses screen coordinates.
    return wp.rcNormalPosition;
}

static void testZoom(const RECT& work) {
    stage = "maximize";
    checkWindow();
    const RECT normal = normalPosition(false);
    require(ShowWindowAsync(window, SW_MAXIMIZE), "maximize-request");
    const auto end = GetTickCount64() + 3000;
    for (;;) {
        checkWindow();
        // A maximized frame can extend beyond the work area. Remember the actual OS bounds.
        if (IsZoomed(window) && !IsIconic(window) && !popup() && focused() &&
            observed.left <= work.left && observed.top <= work.top &&
            observed.right >= work.right && observed.bottom >= work.bottom) break;
        require(GetTickCount64() < end, "maximize-timeout");
        Sleep(20);
    }
    zoomBounds = observed;
    sample(zoomBounds);
    RECT saved = normalPosition(true);
    require(EqualRect(&normal, &saved), "maximize-normal-bounds");
    maximized = true;

    stage = "zoom-fullscreen";
    checkWindow();
    require(PostMessageW(window, WM_APP + 1, 0, 0), "fullscreen-request");
    waitFor(monitor, true);
    sample(monitor, true);
    zoomFull = true;

    stage = "return-maximized";
    checkWindow();
    require(PostMessageW(window, WM_APP + 1, 0, 0), "windowed-request");
    waitFor(zoomBounds);
    sample(zoomBounds);
    saved = normalPosition(true);
    require(EqualRect(&normal, &saved), "lost-normal-bounds");
    returnedMaximized = true;

    stage = "restore-normal";
    checkWindow();
    require(ShowWindowAsync(window, SW_RESTORE), "restore-request");
    waitFor(initial);
    sample(initial);
    saved = normalPosition(false);
    require(EqualRect(&normal, &saved), "restored-normal-bounds");
    restoredNormal = true;
}

static void run(DWORD cycles, bool zoom) {
    require(cycles <= 100, "cycles-out-of-range");
    require(SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) != nullptr, "dpi");
    process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, FALSE, pid);
    require(process != nullptr, "open-process");
    wchar_t path[1024];
    DWORD size = _countof(path);
    require(QueryFullProcessImageNameW(process, 0, path, &size), "image-name");
    auto suffix = [&](const wchar_t* tail) {
        size_t length = wcslen(tail);
        return size > length && !_wcsicmp(path + size - length, tail);
    };
    require(suffix(L"\\native-min\\qemu-system-x86_64.exe") ||
            suffix(L"\\native-compat\\qemu-system-x86_64.exe"), "wrong-executable");
    checkWindow();
    require(!popup() && !IsZoomed(window) && !IsIconic(window), "start-windowed");
    initial = observed;
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    require(GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &mi), "monitor");
    monitor = mi.rcMonitor;
    RECT work = mi.rcWork;
    stage = "baseline";
    if (!focused()) SetForegroundWindow(window);
    waitFor(initial);
    sample(initial);
    for (DWORD i = 0; i < cycles; ++i) {
        RECT r{};
        stage = "resize";
        for (int margin : {20, 9}) {
            r = work;
            margin += static_cast<int>(i % 4);
            InflateRect(&r, -(work.right-work.left)*margin/100, -(work.bottom-work.top)*margin/100);
            moveTo(r);
            ++resized;
        }
        stage = "minimize";
        checkWindow();
        require(ShowWindowAsync(window, SW_MINIMIZE), "minimize-request");
        waitFor(r, false, true);
        ++minimized;
        stage = "restore";
        checkWindow();
        require(ShowWindowAsync(window, SW_RESTORE), "restore-request");
        waitFor(r);
        sample(r);
        ++restored;
        stage = "fullscreen";
        checkWindow();
        require(PostMessageW(window, WM_APP + 1, 0, 0), "fullscreen-request");
        waitFor(monitor, true);
        sample(monitor, true);
        ++entered;
        stage = "windowed";
        checkWindow();
        require(PostMessageW(window, WM_APP + 1, 0, 0), "windowed-request");
        waitFor(r);
        sample(r);
        ++exited;
    }
    stage = "original-size";
    moveTo(initial);
    if (zoom) testZoom(work);
    stage = "complete";
}

int main(int argc, char** argv) {
    DWORD cycles = 5;
    bool zoom = argc == 4 && !strcmp(argv[3], "zoom");
    const char* failure = nullptr;
    try {
        require(argc == 2 || argc == 3 || zoom, "usage-pid-cycles-zoom");
        pid = number(argv[1]);
        if (argc >= 3) cycles = number(argv[2]);
        run(cycles, zoom);
    } catch (const char* reason) {
        failure = reason;
    }
    printf("{\"passed\":%s,\"pid\":%lu,\"hwnd\":\"%p\",\"cycles\":%lu,\"stage\":\"%s\",\"error\":\"%s\","
           "\"visible\":%d,\"identityChecks\":%d,\"resized\":%d,\"minimizedBackground\":%d,"
           "\"restoredForeground\":%d,\"fullscreen\":%d,\"windowed\":%d,\"samples\":%d,"
           "\"minMatchPct\":%d,\"lastNonBlack\":%d,\"bounds\":[%ld,%ld,%ld,%ld],\"physicalInputTested\":false",
           failure ? "false" : "true", pid, window, cycles, stage, failure ? failure : "",
           visible, checks, resized, minimized, restored, entered, exited, sampled, minMatch, nonBlack,
           observed.left, observed.top, observed.right, observed.bottom);
    if (zoom) {
        printf(",\"zoom\":{\"maximized\":%s,\"fullscreen\":%s,\"returnedMaximized\":%s,"
               "\"restoredNormal\":%s,\"bounds\":[%ld,%ld,%ld,%ld]}",
               maximized ? "true" : "false", zoomFull ? "true" : "false",
               returnedMaximized ? "true" : "false", restoredNormal ? "true" : "false",
               zoomBounds.left, zoomBounds.top, zoomBounds.right, zoomBounds.bottom);
    }
    puts("}");
    if (failure && changed) {
        // Restore geometry only when the original QEMU still owns the same window.
        try {
            checkWindow();
            if (IsIconic(window)) ShowWindowAsync(window, SW_RESTORE);
            if (popup()) {
                PostMessageW(window, WM_APP + 1, 0, 0);
                if (maximized && !returnedMaximized) waitFor(zoomBounds);
            }
            if (zoom && IsZoomed(window)) ShowWindowAsync(window, SW_RESTORE);
            SetWindowPos(window, nullptr, initial.left, initial.top, initial.right-initial.left,
                         initial.bottom-initial.top, SWP_NOZORDER | SWP_NOACTIVATE | SWP_ASYNCWINDOWPOS);
        } catch (const char*) {}
    }
    if (process) CloseHandle(process);
    return failure ? 1 : 0;
}
