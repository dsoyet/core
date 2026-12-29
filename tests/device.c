#include <windows.h>
#include <cfgmgr32.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    WCHAR ids[8192];
    CONFIGRET result = CM_Get_Device_ID_ListW(L"PCI", ids, ARRAYSIZE(ids),
        CM_GETIDLIST_FILTER_ENUMERATOR | CM_GETIDLIST_FILTER_PRESENT);
    if (result) { printf("Enumeration failed=%lu\n", result); return 2; }
    const WCHAR prefix[] = L"PCI\\VEN_1AF4&DEV_1050&";
    for (WCHAR *id=ids; *id; id+=wcslen(id)+1) {
        if (_wcsnicmp(id,prefix,ARRAYSIZE(prefix)-1)) continue;
        DEVINST dev;
        ULONG flags, problem;
        result = CM_Locate_DevNodeW(&dev,id,0);
        if (!result) result=CM_Get_DevNode_Status(&flags,&problem,dev,0);
        if (result) { printf("CM error=%lu\n",result); return 2; }
        printf("%ls flags=%lx problem=%lu started=%d\n",id,flags,problem,!!(flags&DN_STARTED));
        return problem || !(flags&DN_STARTED);
    }
    return 3;
}
