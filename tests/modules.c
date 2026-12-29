#include <windows.h>
#include <stdio.h>

int main(int argc,char **argv) {
    SetErrorMode(SEM_FAILCRITICALERRORS|SEM_NOOPENFILEERRORBOX);
    for (int i=1;i<argc;i++) {
        HMODULE module=LoadLibraryExA(argv[i],NULL,LOAD_LIBRARY_SEARCH_SYSTEM32);
        if (!module) printf("%s error=%lu\n",argv[i],GetLastError());
        else {
            char path[MAX_PATH]={0};
            GetModuleFileNameA(module,path,sizeof path);
            printf("%s %s\n",argv[i],path);
            FreeLibrary(module);
        }
    }
}
