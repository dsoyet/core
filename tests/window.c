#define COBJMACROS
#include <windows.h>
#include <dxgi.h>
#include <stdio.h>

static int key, mouse;
static LRESULT CALLBACK window(HWND h, UINT m, WPARAM w, LPARAM l) {
    switch (m) {
    case WM_TIMER: InvalidateRect(h,NULL,FALSE); return 0;
    case WM_MOUSEMOVE: mouse++; break;
    case WM_KEYDOWN:
        key++;
        if (w == VK_ESCAPE) DestroyWindow(h);
        return 0;
    case WM_DESTROY: PostQuitMessage(0); return 0;
    case WM_PAINT: {
        PAINTSTRUCT ps;
        HDC dc = BeginPaint(h, &ps);
        HBRUSH b = CreateSolidBrush(RGB(32,192,96));
        FillRect(dc, &ps.rcPaint, b);
        DeleteObject(b);
        static int paints;
        if (++paints==5 || paints==25) {
            HDC screen=GetDC(NULL);
            printf("paint=%d client=%lx screen=%lx\n",paints,GetPixel(dc,100,100),GetPixel(screen,100,100));
            ReleaseDC(NULL,screen);
        }
        EndPaint(h, &ps);
        return 0;
    }
    }
    return DefWindowProc(h,m,w,l);
}

int main(int argc, char **argv) {
    setbuf(stdout,NULL);
    DWORD session, size;
    char station[128]={0}, desktop[128]={0};
    ProcessIdToSessionId(GetCurrentProcessId(),&session);
    GetUserObjectInformationA(GetProcessWindowStation(),UOI_NAME,station,sizeof station,&size);
    GetUserObjectInformationA(GetThreadDesktop(GetCurrentThreadId()),UOI_NAME,desktop,sizeof desktop,&size);
    printf("session=%lu station=%s desktop=%s\n",session,station,desktop);
    const char *names[]={"d3d11.dll","d3d12.dll","dxgi.dll"};
    HMODULE mod=NULL;
    for (int i=0;i<3;i++) {
        mod=LoadLibraryA(names[i]);
        printf("%s error=%lu\n",names[i],mod?0:GetLastError());
    }
    HRESULT (WINAPI *factory)(REFIID,void**)=(void*)GetProcAddress(mod,"CreateDXGIFactory1");
    IDXGIFactory1 *f=NULL;
    HRESULT hr=factory?factory(&IID_IDXGIFactory1,(void**)&f):E_NOINTERFACE;
    printf("factory=%08lx\n",hr);
    if (f) {
        IDXGIAdapter1 *a;
        for (UINT i=0;IDXGIFactory1_EnumAdapters1(f,i,&a)==S_OK;i++) {
            DXGI_ADAPTER_DESC1 d={0};
            IDXGIAdapter1_GetDesc1(a,&d);
            printf("adapter=%04x:%04x flags=%u luid_0x%08lX_0x%08lX %ls\n",
                d.VendorId,d.DeviceId,d.Flags,d.AdapterLuid.HighPart,d.AdapterLuid.LowPart,d.Description);
            IDXGIAdapter1_Release(a);
        }
        IDXGIFactory1_Release(f);
    }
    if (argc>1) return 0;
    DISPLAY_DEVICE dd={.cb=sizeof dd};
    for (int i=0;EnumDisplayDevices(NULL,i,&dd,0);i++) {
        printf("display=%s flags=%lx %s\n",dd.DeviceName,dd.StateFlags,dd.DeviceString);
    }
    WNDCLASS wc={.lpfnWndProc=window,.hInstance=GetModuleHandle(NULL),.lpszClassName="CoreGraphics"};
    RegisterClass(&wc);
    HWND h=CreateWindow(wc.lpszClassName,"Core V1",WS_POPUP|WS_VISIBLE,0,0,
        GetSystemMetrics(SM_CXSCREEN),GetSystemMetrics(SM_CYSCREEN),NULL,NULL,wc.hInstance,NULL);
    if (!h) { printf("window error=%lu\n",GetLastError()); return 1; }
    SetTimer(h,1,200,NULL);
    SetWindowPos(h,HWND_TOPMOST,0,0,0,0,SWP_NOMOVE|SWP_NOSIZE);
    SetForegroundWindow(h);
    UpdateWindow(h);
    printf("visible=%d\n",IsWindowVisible(h));
    MSG msg;
    while(GetMessage(&msg,NULL,0,0)>0) DispatchMessage(&msg);
    printf("closed key=%d mouse=%d\n",key,mouse);
    return !(key && mouse);
}
