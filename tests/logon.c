#define UNICODE
#define _UNICODE
#include <windows.h>
#include <lm.h>
#include <bcrypt.h>
#include <userenv.h>
#include <stdio.h>

// Only the local Administrator console of a disposable Validation OS lab.
// Never assign a privilege or alter a window station, desktop or file ACL.
static void privilege(HANDLE caller, LPCWSTR name) {
    LUID id;
    DWORD size;
    if (!LookupPrivilegeValueW(NULL,name,&id)) exit(2);
    GetTokenInformation(caller,TokenPrivileges,NULL,0,&size);
    TOKEN_PRIVILEGES *p=malloc(size);
    if (!p || !GetTokenInformation(caller,TokenPrivileges,p,size,&size)) exit(2);
    const char *state="absent";
    for (DWORD i=0;i<p->PrivilegeCount;i++) {
        LUID_AND_ATTRIBUTES a=p->Privileges[i];
        if (a.Luid.LowPart==id.LowPart && a.Luid.HighPart==id.HighPart)
            state=(a.Attributes & SE_PRIVILEGE_ENABLED) ? "enabled" : "disabled";
    }
    free(p);
    printf("%ls=%s\n",name,state);
}

static void result(const char *api,BOOL ok,PROCESS_INFORMATION *child) {
    if (!ok) {
        printf("%s=%lu\n",api,GetLastError());
        return;
    }
    DWORD status=STILL_ACTIVE;
    WaitForSingleObject(child->hProcess,10000);
    GetExitCodeProcess(child->hProcess,&status);
    CloseHandle(child->hThread);
    CloseHandle(child->hProcess);
    printf("%s=0 child=0x%08lx\n",api,status);
}

int main(void) {
    WCHAR machine[256],who[256],station[128],desktop[128],secret[48]=L"Aa!9";
    DWORD size=256,session=0;
    HANDLE caller;
    if (!GetComputerNameW(machine,&size) || (_wcsicmp(machine,L"minwinpc") && wcsncmp(machine,L"MVOS",4)) ||
        !ProcessIdToSessionId(GetCurrentProcessId(),&session) || !session ||
        !GetUserObjectInformationW(GetProcessWindowStation(),UOI_NAME,station,sizeof station,&size) ||
        !GetUserObjectInformationW(GetThreadDesktop(GetCurrentThreadId()),UOI_NAME,desktop,sizeof desktop,&size) ||
        _wcsicmp(station,L"WinSta0") || _wcsicmp(desktop,L"Default")) return 1;
    size=256;
    if (!GetUserNameW(who,&size) || _wcsicmp(who,L"Administrator") ||
        !OpenProcessToken(GetCurrentProcess(),TOKEN_QUERY,&caller)) return 1;
    printf("caller=%ls session=%lu station=%ls desktop=%ls\n",who,session,station,desktop);
    privilege(caller,SE_ASSIGNPRIMARYTOKEN_NAME);
    privilege(caller,SE_INCREASE_QUOTA_NAME);
    privilege(caller,SE_IMPERSONATE_NAME);
    privilege(caller,SE_RESTORE_NAME);
    privilege(caller,SE_BACKUP_NAME);
    CloseHandle(caller);
    SC_HANDLE scm=OpenSCManagerW(NULL,NULL,SC_MANAGER_CONNECT);
    if (!scm) return 2;
    SC_HANDLE service=OpenServiceW(scm,L"seclogon",SERVICE_QUERY_STATUS);
    printf("seclogon=%lu\n",service ? 0UL : GetLastError());
    if (service) CloseServiceHandle(service);
    CloseServiceHandle(scm);

    BYTE nonce[16];
    if (BCryptGenRandom(NULL,nonce,sizeof nonce,BCRYPT_USE_SYSTEM_PREFERRED_RNG)) return 2;
    for (int i=0;i<16;i++) swprintf(secret+4+i*2,3,L"%02x",nonce[i]);
    SecureZeroMemory(nonce,sizeof nonce);
    USER_INFO_1 user={.usri1_name=L"CoreLogonProbe",.usri1_password=secret,
        .usri1_priv=USER_PRIV_USER,.usri1_flags=UF_SCRIPT|UF_NORMAL_ACCOUNT};
    DWORD add=NetUserAdd(NULL,1,(BYTE*)&user,NULL);
    printf("NetUserAdd=%lu\n",add);
    if (add) return 3;
    HANDLE token;
    BOOL login=LogonUserW(user.usri1_name,L".",secret,LOGON32_LOGON_INTERACTIVE,LOGON32_PROVIDER_DEFAULT,&token);
    printf("LogonUser=%lu\n",login ? 0UL : GetLastError());
    if (login) {
        TOKEN_STATISTICS stats;
        DWORD target;
        BYTE sid[SECURITY_MAX_SID_SIZE];
        DWORD bytes=sizeof sid;
        BOOL admin;
        if (GetTokenInformation(token,TokenStatistics,&stats,sizeof stats,&size) &&
            GetTokenInformation(token,TokenSessionId,&target,sizeof target,&size))
            printf("targetSession=%lu primary=%d logonLuid=%lx-%lx\n",target,
                   stats.TokenType==TokenPrimary,stats.AuthenticationId.HighPart,stats.AuthenticationId.LowPart);
        HANDLE duplicate;
        if (DuplicateToken(token,SecurityIdentification,&duplicate)) {
            if (CreateWellKnownSid(WinBuiltinAdministratorsSid,NULL,sid,&bytes) &&
                CheckTokenMembership(duplicate,sid,&admin)) printf("admin=%d\n",admin);
            CloseHandle(duplicate);
        }
        PROFILEINFOW profile={.dwSize=sizeof profile,.dwFlags=PI_NOUI,.lpUserName=user.usri1_name};
        BOOL loaded=LoadUserProfileW(token,&profile);
        printf("LoadUserProfile=%lu\n",loaded ? 0UL : GetLastError());
        WCHAR path[MAX_PATH];
        size=MAX_PATH;
        if (loaded && GetUserProfileDirectoryW(token,path,&size)) printf("profile=%ls\n",path);
        LPVOID env=NULL;
        if (CreateEnvironmentBlock(&env,token,FALSE)) {
            STARTUPINFOW startup={.cb=sizeof startup,.lpDesktop=L"WinSta0\\Default"};
            PROCESS_INFORMATION child;
            WCHAR app[]=L"C:\\Windows\\System32\\cmd.exe";
            WCHAR a[]=L"cmd.exe /d /c exit 0",b[]=L"cmd.exe /d /c exit 0",c[]=L"cmd.exe /d /c exit 0";
            DWORD flags=CREATE_UNICODE_ENVIRONMENT | CREATE_NEW_CONSOLE;
            result("CreateProcessAsUser",CreateProcessAsUserW(token,app,a,NULL,NULL,FALSE,flags,
                   env,L"C:\\Windows",&startup,&child),&child);
            result("CreateProcessWithToken",CreateProcessWithTokenW(token,0,app,b,flags,
                   env,L"C:\\Windows",&startup,&child),&child);
            result("CreateProcessWithLogon",CreateProcessWithLogonW(user.usri1_name,L".",secret,
                   0,app,c,flags,env,L"C:\\Windows",&startup,&child),&child);
            DestroyEnvironmentBlock(env);
        } else printf("CreateEnvironmentBlock=%lu\n",GetLastError());
        if (loaded && !UnloadUserProfile(token,profile.hProfile)) printf("UnloadUserProfile=%lu\n",GetLastError());
        CloseHandle(token);
    }
    SecureZeroMemory(secret,sizeof secret);
    DWORD remove=NetUserDel(NULL,user.usri1_name);
    printf("NetUserDel=%lu\n",remove);
    return !login || remove!=0;
}
