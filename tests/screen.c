#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    if (argc<2) return 1;
    SetProcessDPIAware();
    DWORD pid=strtoul(argv[1],NULL,10), owner=0;
    for (HWND h=GetTopWindow(NULL);h;h=GetWindow(h,GW_HWNDNEXT)) {
        GetWindowThreadProcessId(h,&owner);
        RECT r;
        if (owner!=pid || !IsWindowVisible(h) ||
            !GetClientRect(h,&r) || r.right<200 || r.bottom<200) continue;
        if (IsIconic(h)) ShowWindow(h,SW_SHOWNOACTIVATE);
        if (!(GetWindowLong(h,GWL_EXSTYLE)&WS_EX_TOPMOST))
            SetWindowPos(h,HWND_TOPMOST,16,16,960,640,SWP_NOACTIVATE);
        GetClientRect(h,&r);
        POINT pt={r.right/2,r.bottom/2};
        if (argc>2) { pt.x=r.right/5; pt.y=r.bottom/4; }
        ClientToScreen(h,&pt);
        if (GetAncestor(WindowFromPoint(pt),GA_ROOT)!=h) continue;
        HDC screen=GetDC(NULL);
        COLORREF rgb=GetPixel(screen,pt.x,pt.y);
        ReleaseDC(NULL,screen);
        printf("pid=%lu client=%ldx%ld pixel=%06lx\n",pid,r.right,r.bottom,rgb);
        return 0;
    }
    puts("No unobscured SDL sample");
    return 0;
}
