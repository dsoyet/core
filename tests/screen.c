#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    if (argc<2) return 1;
    SetProcessDPIAware();
    int unified = argc > 4 && !strcmp(argv[3], "unified");
    DWORD pid=strtoul(argv[1],NULL,10), owner=0;
    for (HWND h=GetTopWindow(NULL);h;h=GetWindow(h,GW_HWNDNEXT)) {
        GetWindowThreadProcessId(h,&owner);
        RECT r;
        if (owner!=pid || !IsWindowVisible(h) ||
            !GetClientRect(h,&r) || r.right<200 || r.bottom<200) continue;
        char cls[64]={0};
        GetClassNameA(h,cls,sizeof cls);
        if ((unified || getenv("WINQ_BLOB_VK")!=NULL) != (strcmp(cls,"WINQ-Vulkan")==0)) continue;
        if (IsIconic(h)) ShowWindow(h,SW_SHOWNOACTIVATE);
        if (!(GetWindowLong(h,GWL_EXSTYLE)&WS_EX_TOPMOST))
            SetWindowPos(h,HWND_TOPMOST,16,16,0,0,SWP_NOACTIVATE|SWP_NOSIZE);
        if (unified) {
            int tick=atoi(argv[4]);
            printf("hwnd=%p ",(void*)h);
            if (tick==4 || tick==12) {
                if (!SetWindowPos(h,NULL,0,0,tick==4 ? 1080 : 960,640,
                                  SWP_NOZORDER|SWP_NOMOVE|SWP_NOACTIVATE)) return 2;
            }
        }
        if (argc>3 && getenv("WINQ_BLOB_VK")) {
            int tick=atoi(argv[3]);
            if (tick==4 && !SetWindowPos(h,NULL,0,0,960,640,
                                         SWP_NOZORDER|SWP_NOMOVE|SWP_NOACTIVATE)) return 2;
            if (tick==9) {
                printf("closing=%p ",(void*)h);
                return PostMessage(h,WM_CLOSE,0,0)?0:3;
            }
            LPARAM pos=MAKELPARAM(300+40*(tick%2),240+10*(tick%2));
            if (!PostMessage(h,WM_MOUSEMOVE,0,pos) ||
                (argc>4 && (!PostMessage(h,WM_LBUTTONDOWN,MK_LBUTTON,pos) ||
                            !PostMessage(h,WM_LBUTTONUP,0,pos))) ||
                !PostMessage(h,WM_KEYDOWN,'A',0x001e0001) ||
                !PostMessage(h,WM_KEYUP,'A',0xc01e0001)) return 4;
            printf("hwnd=%p ",(void*)h);
        }
        GetClientRect(h,&r);
        POINT pt={r.right/2,r.bottom/2};
        if (argc>2) { pt.x=r.right/4; pt.y=r.bottom/3; }
        ClientToScreen(h,&pt);
        if (GetAncestor(WindowFromPoint(pt),GA_ROOT)!=h) continue;
        HDC screen=GetDC(NULL);
        if (!screen) continue;
        COLORREF rgb=GetPixel(screen,pt.x,pt.y);
        if (rgb==CLR_INVALID) { ReleaseDC(NULL,screen); continue; }
        if (argc>2) {
            for (int y=2;y<=6;y+=2) for (int x=2;x<=6;x+=2) {
                POINT q={r.right*x/8,r.bottom*y/8};
                ClientToScreen(h,&q);
                if (GetAncestor(WindowFromPoint(q),GA_ROOT)!=h) continue;
                COLORREF color=GetPixel(screen,q.x,q.y);
                if (color!=CLR_INVALID) printf("p%d%d=%06lx ",x,y,color);
            }
        }
        ReleaseDC(NULL,screen);
        printf("pid=%lu client=%ldx%ld pixel=%06lx\n",pid,r.right,r.bottom,rgb);
        return 0;
    }
    puts("No unobscured window sample");
    return 0;
}
