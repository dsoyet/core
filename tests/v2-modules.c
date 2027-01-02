#include <windows.h>
#include <tlhelp32.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>

static int selected(const WCHAR *name) {
    return !_wcsicmp(name,L"zed.exe") || !_wcsicmp(name,L"codex-acp.exe") ||
           !_wcsicmp(name,L"chrome.exe") || !_wcsicmp(name,L"shell.exe");
}

static void print_name(const WCHAR *name) {
    for (; *name; name++) {
        if (*name >= 32 && *name < 127 && *name != '"' && *name != '\\')
            putchar(*name);
        else
            printf("\\u%04x",(unsigned)*name);
    }
}

int main(int argc, char **argv) {
    if (argc == 2 && !strcmp(argv[1],"--test")) {
        putchar('"');
        print_name(L"test\u4e2d.dll");
        putchar('"');
        return 0;
    }
    PROCESSENTRY32W proc = {.dwSize=sizeof(proc)};
    HANDLE processes = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS,0);
    if (!Process32FirstW(processes,&proc)) return 1;
    int first = 1;
    putchar('[');
    do {
        if (!selected(proc.szExeFile)) continue;
        if (!first) putchar(',');
        first = 0;
        printf("{\"pid\":%lu,\"name\":\"", proc.th32ProcessID);
        print_name(proc.szExeFile);
        printf("\",\"modules\":[");
        MODULEENTRY32W info = {.dwSize=sizeof(info)};
        HANDLE modules = CreateToolhelp32Snapshot(TH32CS_SNAPMODULE,proc.th32ProcessID);
        DWORD error = 0;
        if (modules != INVALID_HANDLE_VALUE && Module32FirstW(modules,&info)) {
            do {
                putchar('"');
                print_name(info.szModule);
                putchar('"');
                if (!Module32NextW(modules,&info)) break;
                putchar(',');
            } while (1);
        } else error = GetLastError();
        if (modules != INVALID_HANDLE_VALUE) CloseHandle(modules);
        printf("],\"error\":%lu}",error);
    } while (Process32NextW(processes,&proc));
    CloseHandle(processes);
    puts("]");
    return 0;
}

