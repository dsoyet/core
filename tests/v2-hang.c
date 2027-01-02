// Read only the lab Zed image. No memory dumps, arguments, user data or external symbols.
#define PSAPI_VERSION 2
#include <windows.h>
#include <tlhelp32.h>
#include <psapi.h>
#include <dbghelp.h>
#include <stdio.h>
#include <stdlib.h>

static void frame(HANDLE process, DWORD64 address) {
    MEMORY_BASIC_INFORMATION region;
    char name[MAX_PATH];
    if (VirtualQueryEx(process, (void *)address, &region, sizeof region) &&
        region.Type == MEM_IMAGE &&
        GetModuleBaseNameA(process, (HMODULE)region.AllocationBase, name, sizeof name)) {
        printf(" %s+0x%llx", name, address - (DWORD64)region.AllocationBase);
    }
}

static void capture(HANDLE process, DWORD pid, DWORD tid, BOOL symbols) {
    HANDLE thread = OpenThread(THREAD_QUERY_LIMITED_INFORMATION | THREAD_GET_CONTEXT |
                               THREAD_SUSPEND_RESUME, FALSE, tid);
    if (!thread) return;
    if (GetProcessIdOfThread(thread) != pid || SuspendThread(thread) == (DWORD)-1) {
        CloseHandle(thread);
        return;
    }

    CONTEXT c = {.ContextFlags=CONTEXT_FULL};
    DWORD64 frames[48];
    unsigned count = 0;
    if (GetThreadContext(thread, &c)) {
        frames[count++] = c.Rip;
        STACKFRAME64 s = {0};
        s.AddrPC.Offset = c.Rip;
        s.AddrStack.Offset = c.Rsp;
        s.AddrFrame.Offset = c.Rbp;
        s.AddrPC.Mode = s.AddrStack.Mode = s.AddrFrame.Mode = AddrModeFlat;
        for (int i = 1; symbols && i < 48; i++) {
            if (!StackWalk64(IMAGE_FILE_MACHINE_AMD64, process, thread, &s, &c, NULL,
                             SymFunctionTableAccess64, SymGetModuleBase64, NULL) || !s.AddrPC.Offset) break;
            if (i != 1 || frames[0] != s.AddrPC.Offset) frames[count++] = s.AddrPC.Offset;
        }
    }
    ResumeThread(thread);
    CloseHandle(thread);
    printf("tid=%lu", tid);
    for (unsigned i = 0; i < count; i++) frame(process, frames[i]);
    putchar('\n');
}

int main(int argc, char **argv) {
    if (argc != 2) return 1;
    DWORD pid = strtoul(argv[1], NULL, 10);
    HANDLE p = OpenProcess(PROCESS_QUERY_INFORMATION | PROCESS_VM_READ, FALSE, pid);
    if (!p) { printf("open error=%lu\n", GetLastError()); return 2; }
    WCHAR image[MAX_PATH];
    DWORD size = MAX_PATH;
    if (!QueryFullProcessImageNameW(p, 0, image, &size) ||
        _wcsicmp(image, L"C:\\Core\\apps\\zed\\Zed.exe")) {
        CloseHandle(p);
        return 3;
    }
    SymSetOptions(SYMOPT_NO_PROMPTS | SYMOPT_FAIL_CRITICAL_ERRORS | SYMOPT_DEFERRED_LOADS |
                  SYMOPT_IGNORE_CVREC | SYMOPT_PUBLICS_ONLY | SYMOPT_DISABLE_SYMSRV_AUTODETECT);
    BOOL symbols = SymInitialize(p, "C:\\Core\\apps\\zed", TRUE);
    if (!symbols) printf("unwind error=%lu\n", GetLastError());
    THREADENTRY32 item = {.dwSize=sizeof(item)};
    HANDLE all = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
    if (Thread32First(all, &item)) {
        do {
            if (item.th32OwnerProcessID == pid) capture(p, pid, item.th32ThreadID, symbols);
        } while (Thread32Next(all, &item));
    }
    if (all != INVALID_HANDLE_VALUE) CloseHandle(all);
    if (symbols) SymCleanup(p);
    CloseHandle(p);
    return 0;
}
