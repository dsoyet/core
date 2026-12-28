#include <windows.h>
#include <cfgmgr32.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    char id[]="PCI\\VEN_1AF4&DEV_1050&SUBSYS_11001AF4&REV_01\\3&11583659&0&18";
    DEVINST dev;
    ULONG flags, problem;
    CONFIGRET result = CM_Locate_DevNodeA(&dev,id,0);
    if (!result) result=CM_Get_DevNode_Status(&flags,&problem,dev,0);
    if (result) { printf("CM error=%lu\n",result); return 2; }
    printf("%s flags=%lx problem=%lu started=%d\n",id,flags,problem,!!(flags&DN_STARTED));
    return problem || !(flags&DN_STARTED);
}
