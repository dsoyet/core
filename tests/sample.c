#include <windows.h>
#include <tlhelp32.h>
#include <stdio.h>
#include <wchar.h>

static unsigned files, dlls, skipped;
static void walk(const wchar_t *dir) {
    wchar_t path[1024];
    WIN32_FIND_DATAW f;
    if (wcslen(dir) > 750) { skipped++; return; }
    swprintf(path, 1024, L"%ls\\*", dir);
    HANDLE h = FindFirstFileW(path, &f);
    if (h == INVALID_HANDLE_VALUE) { skipped++; return; }
    do {
        if (f.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) continue;
        if (f.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
            if (!wcscmp(f.cFileName,L".") || !wcscmp(f.cFileName,L"..")) continue;
            swprintf(path, 1024, L"%ls\\%ls", dir, f.cFileName);
            walk(path);
        } else {
            files++;
            wchar_t *ext = wcsrchr(f.cFileName, L'.');
            if (ext && !_wcsicmp(ext, L".dll")) dlls++;
        }
    } while (FindNextFileW(h, &f));
    FindClose(h);
}

static ULONGLONG ticks(FILETIME f) {
    return ((ULONGLONG)f.dwHighDateTime << 32) | f.dwLowDateTime;
}

int main(void) {
    FILETIME idle, kernel, user;
    ULONGLONG start = 0, busy = 0;
    for (int i = 0; i <= 5; i++) {
        if (!GetSystemTimes(&idle,&kernel,&user)) return 1;
        if (!i) { start = ticks(kernel)+ticks(user); busy = ticks(idle); }
        if (i < 5) Sleep(1000);
    }
    MEMORYSTATUSEX mem = {.dwLength=sizeof(mem)};
    ULARGE_INTEGER total, freeBytes;
    if (!GlobalMemoryStatusEx(&mem) || !GetDiskFreeSpaceExW(L"C:\\",NULL,&total,&freeBytes)) return 2;
    SC_HANDLE scm = OpenSCManagerW(NULL,NULL,SC_MANAGER_ENUMERATE_SERVICE);
    BYTE buf[256*1024];
    DWORD need, count;
    if (!scm || !EnumServicesStatusExA(scm,SC_ENUM_PROCESS_INFO, SERVICE_WIN32,SERVICE_ACTIVE,
        buf,sizeof(buf),&need,&count,NULL,NULL)) return 3;
    unsigned services = 0;
    for (DWORD i=0; i<count; i++)
        services += ((ENUM_SERVICE_STATUS_PROCESSA*)buf)[i].ServiceStatusProcess.dwCurrentState == SERVICE_RUNNING;
    CloseServiceHandle(scm);
    PROCESSENTRY32W p = {.dwSize=sizeof(p)};
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS,0);
    if (!Process32FirstW(snap,&p)) return 4;
    unsigned processes=0;
    do { processes++; } while (Process32NextW(snap,&p));
    CloseHandle(snap);
    walk(L"\\\\?\\C:\\Windows");
    printf("{\"cpuPercent\":%.2f,\"freeKiB\":%llu,\"usedBytes\":%llu,\"services\":%u,"
           "\"processes\":%u,\"files\":%u,\"dlls\":%u,\"skipped\":%u}\n",
           100.0 - 100.0*(ticks(idle)-busy)/(ticks(kernel)+ticks(user)-start),
           mem.ullAvailPhys/1024,total.QuadPart-freeBytes.QuadPart,services,processes,files,dlls,skipped);
    return 0;
}
