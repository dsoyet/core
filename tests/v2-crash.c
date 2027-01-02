// Diagnostic only. Start in the affected local session with stdout redirected.
// No dumps, private symbols, absolute paths, command lines or application output.
#define PSAPI_VERSION 2
#include <windows.h>
#include <psapi.h>
#include <dbghelp.h>
#include <delayimp.h>
#include <stdio.h>
#include <string.h>

static void frame(HANDLE process, DWORD64 pc) {
    MEMORY_BASIC_INFORMATION m;
    char name[MAX_PATH];
    if (VirtualQueryEx(process, (void *)pc, &m, sizeof m) && m.Type == MEM_IMAGE &&
        GetModuleBaseNameA(process, (HMODULE)m.AllocationBase, name, sizeof name)) {
        printf(" %s+0x%llx\n", name, pc - (DWORD64)m.AllocationBase);
    } else {
        puts(" <unknown>");
    }
}

static void stack(HANDLE process, DWORD tid) {
    HANDLE thread = OpenThread(THREAD_GET_CONTEXT | THREAD_QUERY_INFORMATION, FALSE, tid);
    CONTEXT c = {.ContextFlags = CONTEXT_FULL};
    if (!thread || !GetThreadContext(thread, &c)) {
        printf("context error=%lu\n", GetLastError());
        if (thread) CloseHandle(thread);
        return;
    }
    frame(process, c.Rip);
    SymSetOptions(SYMOPT_NO_PROMPTS | SYMOPT_FAIL_CRITICAL_ERRORS | SYMOPT_DEFERRED_LOADS |
                  SYMOPT_IGNORE_CVREC | SYMOPT_PUBLICS_ONLY);
    if (SymInitialize(process, ".", TRUE)) {
        STACKFRAME64 s = {0};
        s.AddrPC.Offset = c.Rip;
        s.AddrStack.Offset = c.Rsp;
        s.AddrFrame.Offset = c.Rbp;
        s.AddrPC.Mode = s.AddrStack.Mode = s.AddrFrame.Mode = AddrModeFlat;
        for (int i = 0; i < 48; i++) {
            if (!StackWalk64(IMAGE_FILE_MACHINE_AMD64, process, thread, &s, &c, NULL,
                             SymFunctionTableAccess64, SymGetModuleBase64, NULL) || !s.AddrPC.Offset) break;
            frame(process, s.AddrPC.Offset);
        }
        SymCleanup(process);
    } else {
        printf("unwind error=%lu\n", GetLastError());
    }
    CloseHandle(thread);
}

static void import_name(HANDLE process, const char *ptr) {
    char name[128];
    if (ReadProcessMemory(process, ptr, name, sizeof name, NULL)) {
        name[sizeof name - 1] = 0;
        if (strspn(name, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_@.-") == strlen(name))
            printf("%s", name);
    }
}

static void delay_failure(HANDLE process, const EXCEPTION_RECORD *e) {
    DelayLoadInfo info;
    if (!e->NumberParameters ||
        !ReadProcessMemory(process, (void *)e->ExceptionInformation[0], &info, sizeof info, NULL) ||
        info.cb != sizeof info) return;
    printf("delay error=%lu import=", info.dwLastError);
    import_name(process, info.szDll);
    putchar('!');
    if (info.dlp.fImportByName) import_name(process, info.dlp.szProcName);
    else printf("#%lu", info.dlp.dwOrdinal);
    putchar('\n');
}

int main(void) {
    WCHAR command[] = L"C:\\Core\\apps\\chromium\\chrome.exe --user-data-dir=U:\\ChromiumDiagnostic "
                      L"--no-first-run --no-default-browser-check about:blank";
    STARTUPINFOW startup = {.cb = sizeof startup};
    PROCESS_INFORMATION pi;
    if (!CreateProcessW(NULL, command, NULL, NULL, FALSE, DEBUG_ONLY_THIS_PROCESS, NULL,
                        NULL, &startup, &pi)) {
        printf("launch error=%lu\n", GetLastError());
        return 1;
    }
    DebugSetProcessKillOnExit(FALSE);
    DWORD initial = 1, captured = 0;
    ULONGLONG start = GetTickCount64();
    for (;;) {
        DEBUG_EVENT ev;
        if (GetTickCount64() - start > 45000 || !WaitForDebugEvent(&ev, 45000)) {
            DebugActiveProcessStop(pi.dwProcessId);
            puts("detached");
            return 2;
        }
        DWORD status = DBG_CONTINUE;
        switch (ev.dwDebugEventCode) {
        case CREATE_PROCESS_DEBUG_EVENT:
            if (ev.u.CreateProcessInfo.hFile) CloseHandle(ev.u.CreateProcessInfo.hFile);
            break;
        case LOAD_DLL_DEBUG_EVENT:
            if (ev.u.LoadDll.hFile) CloseHandle(ev.u.LoadDll.hFile);
            break;
        case EXCEPTION_DEBUG_EVENT: {
            EXCEPTION_RECORD *e = &ev.u.Exception.ExceptionRecord;
            DWORD code = e->ExceptionCode;
            if (initial && code == EXCEPTION_BREAKPOINT) { initial = 0; break; }
            status = DBG_EXCEPTION_NOT_HANDLED;
            if (code == 0xc06d007e || code == 0xc06d007f) delay_failure(pi.hProcess, e);
            if (code == EXCEPTION_STACK_OVERFLOW || !ev.u.Exception.dwFirstChance ||
                ((code == EXCEPTION_ACCESS_VIOLATION || code == EXCEPTION_BREAKPOINT ||
                  code == EXCEPTION_ILLEGAL_INSTRUCTION || code == 0xc0000409 ||
                  code == 0xc06d007e || code == 0xc06d007f) && captured++ < 6)) {
                printf("exception=0x%08lx first=%lu\n", code, ev.u.Exception.dwFirstChance);
                stack(pi.hProcess, ev.dwThreadId);
                fflush(stdout);
            }
            break;
        }
        case EXIT_PROCESS_DEBUG_EVENT:
            printf("exit=0x%08lx\n", ev.u.ExitProcess.dwExitCode);
            ContinueDebugEvent(ev.dwProcessId, ev.dwThreadId, DBG_CONTINUE);
            return ev.u.ExitProcess.dwExitCode != 0;
        }
        ContinueDebugEvent(ev.dwProcessId, ev.dwThreadId, status);
    }
}
