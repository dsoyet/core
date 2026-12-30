/* Guest-side hit test. Run on the interactive desktop in a writable directory. */
#include <windows.h>
#include <windowsx.h>
#include <stdio.h>

static FILE *logfile;
static RECT targets[3];
static int hit = -1;

static void layout(HWND hwnd)
{
    int w = GetSystemMetrics(SM_CXSCREEN), h = GetSystemMetrics(SM_CYSCREEN);
    SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, w, h, SWP_SHOWWINDOW);
    fprintf(logfile, "screen %d %d dpi %u\n", w, h, GetDpiForWindow(hwnd));
    for (int i = 0; i < 3; ++i) {
        int x = w * (i + 1) / 4, y = h * (i + 1) / 4;
        SetRect(&targets[i], x - 24, y - 24, x + 25, y + 25);
        fprintf(logfile, "target %d %d %d\n", i, x, y);
    }
    InvalidateRect(hwnd, NULL, FALSE);
}

static LRESULT CALLBACK probe(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
{
    switch (msg) {
    case WM_DISPLAYCHANGE:
        layout(hwnd);
        return 0;
    case WM_PAINT: {
        PAINTSTRUCT ps;
        HDC dc = BeginPaint(hwnd, &ps);
        HBRUSH brush = GetStockObject(DC_BRUSH);
        SetDCBrushColor(dc, RGB(36, 48, 92));
        FillRect(dc, &ps.rcPaint, brush);
        for (int i = 0; i < 3; ++i) {
            SetDCBrushColor(dc, i == hit ? RGB(40, 200, 125) : RGB(255, 180, 45));
            FillRect(dc, &targets[i], brush);
            RECT mark = targets[i];
            InflateRect(&mark, -22, -22);
            FillRect(dc, &mark, GetStockObject(BLACK_BRUSH));
        }
        EndPaint(hwnd, &ps);
        return 0;
    }
    case WM_MOUSEMOVE:
        fprintf(logfile, "move %d %d\n", GET_X_LPARAM(lp), GET_Y_LPARAM(lp));
        return 0;
    case WM_LBUTTONDOWN: {
        POINT p, event = { GET_X_LPARAM(lp), GET_Y_LPARAM(lp) };
        GetCursorPos(&p);
        hit = -1;
        for (int i = 0; i < 3; ++i) {
            if (PtInRect(&targets[i], event)) {
                hit = i;
            }
        }
        fprintf(logfile, "click %ld %ld cursor %ld %ld hit %d\n",
                event.x, event.y, p.x, p.y, hit);
        InvalidateRect(hwnd, NULL, FALSE);
        return 0;
    }
    case WM_KEYDOWN:
        if (wp == 'A') {
            fprintf(logfile, "A ctrl=%d shift=%d\n", GetKeyState(VK_CONTROL) < 0,
                    GetKeyState(VK_SHIFT) < 0);
        } else if (wp == VK_ESCAPE) {
            DestroyWindow(hwnd);
        }
        return 0;
    case WM_TIMER:
        DestroyWindow(hwnd);
        return 0;
    case WM_DESTROY:
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProc(hwnd, msg, wp, lp);
}

int WINAPI WinMain(HINSTANCE app, HINSTANCE prev, LPSTR args, int show)
{
    WNDCLASS wc = { .lpfnWndProc = probe, .hInstance = app,
                    .hCursor = LoadCursor(NULL, IDC_ARROW),
                    .lpszClassName = "PointerProbe" };
    MSG msg;
    SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    logfile = fopen("pointer.txt", "w");
    if (!logfile || !RegisterClass(&wc)) {
        return 1;
    }
    setbuf(logfile, NULL);
    HWND hwnd = CreateWindow(wc.lpszClassName, "Pointer probe", WS_POPUP,
                             0, 0, 1, 1, NULL, NULL, app, NULL);
    if (!hwnd) {
        return 1;
    }
    layout(hwnd);
    SetForegroundWindow(hwnd);
    SetTimer(hwnd, 1, 180000, NULL);
    while (GetMessage(&msg, NULL, 0, 0) > 0) {
        DispatchMessage(&msg);
    }
    fclose(logfile);
    return 0;
}
