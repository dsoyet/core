// Zed app-local bridge. Route GPUI creation to official DXVK while leaving
// interop on the real system DLL. Never install this in System32.
#include <windows.h>
typedef HRESULT (WINAPI *Interop)(void *dxgi, void **device);
static INIT_ONCE init = INIT_ONCE_STATIC_INIT;
static Interop interop;

static BOOL CALLBACK resolve_interop(PINIT_ONCE once, PVOID param, PVOID *context) {
    WCHAR path[MAX_PATH];
    UINT len = GetSystemDirectoryW(path, MAX_PATH);
    const WCHAR name[] = L"\\d3d11.dll";
    if (!len) return FALSE;
    if (len + ARRAYSIZE(name) > MAX_PATH) {
        SetLastError(ERROR_INSUFFICIENT_BUFFER);
        return FALSE;
    }
    CopyMemory(path + len, name, sizeof(name));
    HMODULE dll = LoadLibraryExW(path, NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!dll) return FALSE;
    interop = (Interop)(void *)GetProcAddress(dll, "CreateDirect3D11DeviceFromDXGIDevice");
    return interop != NULL;
}

HRESULT WINAPI CreateDirect3D11DeviceFromDXGIDevice(void *dxgi, void **device) {
    if (!InitOnceExecuteOnce(&init, resolve_interop, NULL, NULL)) {
        DWORD error = GetLastError();
        return error ? HRESULT_FROM_WIN32(error) : E_FAIL;
    }
    return interop(dxgi, device);
}
