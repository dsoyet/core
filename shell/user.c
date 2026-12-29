#define UNICODE
#include <windows.h>
#include <stdio.h>
#include <sddl.h>

// Validation OS logs on as Administrator. Filter the existing console token.
// This retains the same user SID and profile. It is not a separate account.
static int fail(const char *api) {
    fprintf(stderr, "%s failed: %lu\n",api,GetLastError());
    return 1;
}

static BOOL same_luid(const LUID *a, const LUID *b) {
    return a->LowPart==b->LowPart && a->HighPart==b->HighPart;
}

int main(void) {
    BYTE admin[SECURITY_MAX_SID_SIZE], medium[SECURITY_MAX_SID_SIZE];
    DWORD alen=sizeof admin, mlen=sizeof medium, size=0;
    HANDLE current, token;
    if (!CreateWellKnownSid(WinBuiltinAdministratorsSid,NULL,admin,&alen) ||
        !CreateWellKnownSid(WinMediumLabelSid,NULL,medium,&mlen))
        return fail("CreateWellKnownSid");
    if (!OpenProcessToken(GetCurrentProcess(),TOKEN_QUERY|TOKEN_DUPLICATE|TOKEN_ADJUST_DEFAULT|TOKEN_ASSIGN_PRIMARY,&current))
        return fail("OpenProcessToken");
    // Keep only existing traversal and local shutdown rights. Never grant or
    // enable a privilege. The shutdown utility enables its own local right.
    LUID traverse, shutdown;
    if (!LookupPrivilegeValueW(NULL,SE_CHANGE_NOTIFY_NAME,&traverse) ||
        !LookupPrivilegeValueW(NULL,SE_SHUTDOWN_NAME,&shutdown))
        return fail("LookupPrivilegeValue");
    GetTokenInformation(current,TokenPrivileges,NULL,0,&size);
    TOKEN_PRIVILEGES *privileges = malloc(size);
    if (!privileges || !GetTokenInformation(current,TokenPrivileges,privileges,size,&size))
        return fail("TokenPrivileges");
    DWORD remove_count = 0;
    for (DWORD i=0;i<privileges->PrivilegeCount;i++) {
        LUID_AND_ATTRIBUTES p = privileges->Privileges[i];
        if (!same_luid(&p.Luid,&traverse) && !same_luid(&p.Luid,&shutdown))
            privileges->Privileges[remove_count++] = p;
    }
    SID_AND_ATTRIBUTES disabled = {.Sid=admin};
    if (!CreateRestrictedToken(current,LUA_TOKEN,1,&disabled,
                               remove_count,privileges->Privileges,0,NULL,&token))
        return fail("CreateRestrictedToken");
    if (!GetTokenInformation(token,TokenPrivileges,privileges,size,&size))
        return fail("Filtered TokenPrivileges");
    BOOL can_shutdown = FALSE;
    for (DWORD i=0;i<privileges->PrivilegeCount;i++) {
        LUID *id = &privileges->Privileges[i].Luid;
        if (same_luid(id,&shutdown)) can_shutdown = TRUE;
        else if (!same_luid(id,&traverse)) {
            fputs("Unexpected retained privilege\n",stderr);
            return 1;
        }
    }
    printf("shutdown_available=%d\n",can_shutdown);
    free(privileges);
    CloseHandle(current);
    TOKEN_MANDATORY_LABEL label = {.Label={medium,SE_GROUP_INTEGRITY}};
    if (!SetTokenInformation(token,TokenIntegrityLevel,&label,sizeof label+mlen))
        return fail("SetTokenInformation");
    BYTE buf[sizeof label+SECURITY_MAX_SID_SIZE];
    if (!GetTokenInformation(token,TokenIntegrityLevel,buf,sizeof buf,&size))
        return fail("TokenIntegrityLevel");
    if (!EqualSid(((TOKEN_MANDATORY_LABEL*)buf)->Label.Sid,medium)) {
        fputs("Expected medium integrity\n",stderr);
        return 1;
    }
    GetTokenInformation(token,TokenGroups,NULL,0,&size);
    TOKEN_GROUPS *groups = malloc(size);
    if (!groups || !GetTokenInformation(token,TokenGroups,groups,size,&size))
        return fail("TokenGroups");
    BOOL denied = FALSE;
    for (DWORD i=0;i<groups->GroupCount;i++) {
        SID_AND_ATTRIBUTES g = groups->Groups[i];
        if (EqualSid(g.Sid,admin))
            denied = (g.Attributes & SE_GROUP_USE_FOR_DENY_ONLY) && !(g.Attributes & SE_GROUP_ENABLED);
    }
    free(groups);
    if (!denied) {
        fputs("Expected deny-only Administrators SID\n",stderr);
        return 1;
    }

    puts("Filtered console account, same SID and profile, integrity=8192 administrators=deny-only");
    fflush(stdout);
    // The original default DACL assumes an enabled Administrators group.
    // Limit new process objects to this user and SYSTEM.
    BYTE who[sizeof(TOKEN_USER)+SECURITY_MAX_SID_SIZE];
    if (!GetTokenInformation(token,TokenUser,who,sizeof who,&size)) return fail("User");
    PSID usid=((TOKEN_USER*)who)->User.Sid;
    TOKEN_OWNER owner={usid};
    if (!SetTokenInformation(token,TokenOwner,&owner,sizeof owner)) return fail("Owner");
    PSECURITY_DESCRIPTOR sd;
    LPWSTR str;
    if (!ConvertSidToStringSidW(usid,&str)) return fail("SID");
    WCHAR sddl[512];
    swprintf(sddl,512,L"D:(A;;GA;;;SY)(A;;GA;;;%ls)",str);
    LocalFree(str);
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl,1,&sd,NULL)) return fail("Dacl");
    TOKEN_DEFAULT_DACL acl;
    BOOL pres,def;
    if (!GetSecurityDescriptorDacl(sd,&pres,&acl.DefaultDacl,&def) || !pres || !acl.DefaultDacl)
        return fail("GetSecurityDescriptorDacl");
    if (!SetTokenInformation(token,TokenDefaultDacl,&acl,sizeof acl)) return fail("Default");
    LocalFree(sd);
    STARTUPINFOW startup = {.cb=sizeof startup,.lpDesktop=L"WinSta0\\Default"};
    PROCESS_INFORMATION child;
    WCHAR command[] = L"cmd.exe /d /k C:\\Core\\session.cmd";
    if (!CreateProcessAsUserW(token,L"C:\\Windows\\System32\\cmd.exe",command,NULL,NULL,FALSE,
                             CREATE_NEW_CONSOLE,NULL,L"C:\\Core",&startup,&child))
        return fail("CreateProcessAsUser");
    CloseHandle(token);
    CloseHandle(child.hThread);
    ShowWindow(GetConsoleWindow(),SW_HIDE);
    WaitForSingleObject(child.hProcess,INFINITE);
    DWORD status = 1;
    GetExitCodeProcess(child.hProcess,&status);
    CloseHandle(child.hProcess);
    fprintf(stderr,"session exit=0x%08lx\n",status);
    ShowWindow(GetConsoleWindow(),SW_RESTORE);
    return (int)status;
}
