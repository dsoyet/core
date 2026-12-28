#include <windows.h>
#include <wincrypt.h>
#include <stdio.h>
#include <string.h>

// Trust only the public signer of the pinned M2.0 catalog on the disposable guest.
int main(void) {
    char host[256];
    DWORD len=sizeof host;
    if (!GetComputerNameA(host,&len) || (_stricmp(host,"minwinpc") && strncmp(host,"MVOS",4))) return 1;
    BYTE der[4096], hash[20];
    FILE *f=fopen("C:\\Core\\signer.cer","rb");
    if (!f) return 2;
    DWORD size=fread(der,1,sizeof der,f);
    fclose(f);
    const BYTE expected[]={0x7f,0x3f,0xd2,0xa3,0xbf,0xdb,0xbd,0x55,0xd1,0xaa,
        0xf1,0x18,0x6c,0xc2,0x07,0x22,0xc9,0x36,0xa0,0x80};
    len=sizeof hash;
    if (!CryptHashCertificate(0,CALG_SHA1,0,der,size,hash,&len) ||
        len!=sizeof hash || memcmp(hash,expected,len)) return 3;
    const char *names[]={"ROOT","TrustedPublisher"};
    for (int i=0;i<2;i++) {
        HCERTSTORE s=CertOpenStore(CERT_STORE_PROV_SYSTEM_A,0,0,
            CERT_SYSTEM_STORE_LOCAL_MACHINE,names[i]);
        if (!s || !CertAddEncodedCertificateToStore(s,X509_ASN_ENCODING,der,size,
                CERT_STORE_ADD_USE_EXISTING,NULL)) {
            printf("%s error %lu\n",names[i],GetLastError());
            return 4;
        }
        CertCloseStore(s,0);
    }
    return 0;
}
