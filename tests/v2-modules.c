#include <windows.h>
#include <tlhelp32.h>
#include <sddl.h>
#include <stdio.h>
#include <stdlib.h>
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

static void print_network_capabilities(HANDLE process) {
    HANDLE token;
    if (!OpenProcessToken(process, TOKEN_QUERY, &token)) return;
    DWORD bytes = 0, container = 0;
    if (GetTokenInformation(token, TokenIsAppContainer, &container, sizeof container, &bytes) && container) {
        GetTokenInformation(token, TokenCapabilities, NULL, 0, &bytes);
        TOKEN_GROUPS *caps = malloc(bytes);
        if (caps && GetTokenInformation(token, TokenCapabilities, caps, bytes, &bytes)) {
            int internet = 0, local = 0;
            for (DWORD i = 0; i < caps->GroupCount; ++i) {
                SID_AND_ATTRIBUTES cap = caps->Groups[i];
                if (!(cap.Attributes & SE_GROUP_ENABLED)) continue;
                internet |= IsWellKnownSid(cap.Sid, WinCapabilityInternetClientSid);
                local |= IsWellKnownSid(cap.Sid, WinCapabilityPrivateNetworkClientServerSid);
            }
            if (internet || local) {
                printf(",\"networkCaps\":{\"internetClient\":%d,\"privateNetwork\":%d", internet, local);
                BYTE data[sizeof(TOKEN_MANDATORY_LABEL) + SECURITY_MAX_SID_SIZE];
                WCHAR *sid;
                if (GetTokenInformation(token, TokenAppContainerSid, data, sizeof data, &bytes) &&
                    ConvertSidToStringSidW(((TOKEN_APPCONTAINER_INFORMATION *)data)->TokenAppContainer, &sid)) {
                    printf(",\"packageSid\":\"%ls\"", sid);
                    LocalFree(sid);
                }
                if (GetTokenInformation(token, TokenIntegrityLevel, data, sizeof data, &bytes)) {
                    PSID integrity = ((TOKEN_MANDATORY_LABEL *)data)->Label.Sid;
                    printf(",\"integrity\":%lu", *GetSidSubAuthority(integrity, *GetSidSubAuthorityCount(integrity) - 1));
                }
                putchar('}');
            }
        }
        free(caps);
    }
    CloseHandle(token);
}

static void print_signature_policy(DWORD pid) {
    PROCESS_MITIGATION_BINARY_SIGNATURE_POLICY policy = {0};
    HANDLE process = OpenProcess(PROCESS_QUERY_INFORMATION, FALSE, pid);
    if (process && GetProcessMitigationPolicy(process, ProcessSignaturePolicy, &policy, sizeof policy)) {
        printf(",\"signatureFlags\":%lu,\"microsoftSignedOnly\":%s",
               policy.Flags, policy.MicrosoftSignedOnly ? "true" : "false");
    } else {
        printf(",\"signatureError\":%lu", GetLastError());
    }
    if (process) {
        print_network_capabilities(process);
        CloseHandle(process);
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
        printf("],\"error\":%lu",error);
        if (!_wcsicmp(proc.szExeFile,L"chrome.exe")) print_signature_policy(proc.th32ProcessID);
        putchar('}');
    } while (Process32NextW(processes,&proc));
    CloseHandle(processes);
    puts("]");
    return 0;
}
