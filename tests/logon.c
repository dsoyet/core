#include <windows.h>
#include <lm.h>
#include <bcrypt.h>
#include <stdio.h>

// Probe the guest SAM and interactive logon without saving or printing a password.
int main(void) {
    WCHAR machine[256], secret[48] = L"Aa!9";
    DWORD size=256;
    if (!GetComputerNameW(machine,&size) || (_wcsicmp(machine,L"minwinpc") && wcsncmp(machine,L"MVOS",4))) return 1;
    BYTE nonce[16];
    if (BCryptGenRandom(NULL,nonce,sizeof nonce,BCRYPT_USE_SYSTEM_PREFERRED_RNG)) return 2;
    for (int i=0;i<16;i++) swprintf(secret+4+i*2,3,L"%02x",nonce[i]);
    USER_INFO_1 user={.usri1_name=L"CoreLogonProbe",.usri1_password=secret,
        .usri1_priv=USER_PRIV_USER,.usri1_flags=UF_SCRIPT|UF_NORMAL_ACCOUNT};
    DWORD add=NetUserAdd(NULL,1,(BYTE*)&user,NULL), login=0, remove=0;
    if (!add) {
        HANDLE token;
        if (!LogonUserW(user.usri1_name,L".",secret,LOGON32_LOGON_INTERACTIVE,LOGON32_PROVIDER_DEFAULT,&token))
            login=GetLastError();
        else CloseHandle(token);
        remove=NetUserDel(NULL,user.usri1_name);
    }
    SecureZeroMemory(secret,sizeof secret);
    printf("{\"create\":%lu,\"interactive\":%lu,\"remove\":%lu}\n",add,login,remove);
    return remove!=0;
}
