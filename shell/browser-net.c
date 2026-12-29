// Run only as part of provisioning the Validation OS guest. The broker uses
// separate sockets for loopback and private traffic. Keep these rules scoped
// to the pinned Chromium Network Service on unclassified IPv4 interfaces.
#include <windows.h>
#include <initguid.h>
#include <fwpmu.h>
#include <sddl.h>
#include <stdio.h>

// Pinned revision 1783273, user-mode sandbox profile
// cr.sb.net69221BA4663848783DE8CED5C8C4C2038391A7BF. Changing the executable
// path requires another token inspection and a policy update.
static const WCHAR package_sid[] =
    L"S-1-15-2-2410690078-2383460683-191847518-3154364728-1664738582-1953602424-948841503";
static const WCHAR chrome[] = L"C:\\Core\\apps\\chromium\\chrome.exe";
// Same ALE_USER_ID security descriptor as Windows' InternetClient Default
// Rule. Both token access checks must pass, including the restricted SIDs.
static const WCHAR internet_client[] = L"O:LSD:(A;;CC;;;S-1-15-3-1)(A;;CC;;;WD)(A;;CC;;;AN)";

#define TRY(expr) do { DWORD code = (expr); if (code) { \
    fprintf(stderr, "%s failed 0x%08lx\n", #expr, code); return 1; } } while (0)

static const struct {
    GUID key;
    UINT8 protocol;
    UINT16 port;
} rules[] = {
    {{0x01a2bfa6,0xc2dc,0x7552,{0xb0,0x59,0x2c,0x9b,0xa3,0x11,0xdb,0x2a}}, 6, 80},
    {{0x01a2bfa6,0xc2e5,0x7c0d,{0xa6,0x73,0x59,0x7e,0x0f,0xa6,0x4c,0x1d}}, 6, 443},
    {{0x01a2bfa6,0xc2e5,0x7de0,{0x8e,0x52,0x4f,0x18,0xc5,0x31,0xc3,0xaf}}, 17, 443}
};

int main(int argc, char **argv) {
    if (argc != 2 || (strcmp(argv[1], "install") && strcmp(argv[1], "remove"))) {
        fputs("Usage: browser-net install|remove\n", stderr);
        return 1;
    }
    const BOOL install = !strcmp(argv[1], "install");
    WCHAR edition[32];
    DWORD bytes = sizeof edition;
    TRY(RegGetValueW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion",
                     L"EditionID", RRF_RT_REG_SZ, NULL, edition, &bytes));
    if (wcscmp(edition, L"WinVOS")) {
        fputs("Expected Validation OS\n", stderr);
        return 1;
    }
    PSID sid;
    PSECURITY_DESCRIPTOR descriptor;
    if (!ConvertStringSidToSidW(package_sid, &sid) ||
        !ConvertStringSecurityDescriptorToSecurityDescriptorW(internet_client,
             SDDL_REVISION_1, &descriptor, &bytes)) {
        fprintf(stderr, "Invalid isolation descriptor %lu\n", GetLastError());
        return 1;
    }
    FWP_BYTE_BLOB *app, capability = { bytes, descriptor };
    app = NULL;
    if (install) TRY(FwpmGetAppIdFromFileName0(chrome, &app));

    FWPM_FILTER_CONDITION0 conditions[] = {
        { FWPM_CONDITION_ALE_APP_ID, FWP_MATCH_EQUAL, { FWP_BYTE_BLOB_TYPE, {.byteBlob = app} } },
        { FWPM_CONDITION_ALE_PACKAGE_ID, FWP_MATCH_EQUAL, { FWP_SID, {.sid = sid} } },
        { FWPM_CONDITION_ALE_USER_ID, FWP_MATCH_EQUAL, { FWP_SECURITY_DESCRIPTOR_TYPE, {.sd = &capability} } },
        { FWPM_CONDITION_CURRENT_PROFILE_ID, FWP_MATCH_EQUAL, { FWP_UINT32, {.uint32 = 0} } },
        { FWPM_CONDITION_ORIGINAL_PROFILE_ID, FWP_MATCH_EQUAL, { FWP_UINT32, {.uint32 = 0} } },
        { FWPM_CONDITION_FLAGS, FWP_MATCH_FLAGS_NONE_SET, { FWP_UINT32, {.uint32 = FWP_CONDITION_FLAG_IS_LOOPBACK} } },
        { FWPM_CONDITION_IP_PROTOCOL, FWP_MATCH_EQUAL, { FWP_UINT8, {.uint8 = 6} } },
        { FWPM_CONDITION_IP_REMOTE_PORT, FWP_MATCH_EQUAL, { FWP_UINT16, {.uint16 = 80} } }
    };
    FWPM_FILTER0 filter = {0};
    filter.displayData.name = L"Core Chromium Network Service InternetClient";
    filter.layerKey = FWPM_LAYER_ALE_AUTH_CONNECT_V4;
    filter.subLayerKey = FWPM_SUBLAYER_MPSSVC_APP_ISOLATION;
    filter.action.type = FWP_ACTION_PERMIT;
    filter.flags = FWPM_FILTER_FLAG_PERSISTENT;
    filter.numFilterConditions = ARRAYSIZE(conditions);
    filter.filterCondition = conditions;

    HANDLE engine;
    TRY(FwpmEngineOpen0(NULL, RPC_C_AUTHN_WINNT, NULL, NULL, &engine));
    TRY(FwpmTransactionBegin0(engine, 0));
    // A failing transaction is aborted by BFE on session close. Use soft
    // permits only. Firewall policy in the WF sublayer retains veto power.
    for (size_t i = 0; i < ARRAYSIZE(rules); ++i) {
        filter.filterKey = rules[i].key;
        DWORD status = FwpmFilterDeleteByKey0(engine, &filter.filterKey);
        if (status != (DWORD)FWP_E_FILTER_NOT_FOUND) TRY(status);
        if (install) {
            conditions[6].conditionValue.uint8 = rules[i].protocol;
            conditions[7].conditionValue.uint16 = rules[i].port;
            TRY(FwpmFilterAdd0(engine, &filter, NULL, NULL));
        }
    }
    TRY(FwpmTransactionCommit0(engine));
    FwpmEngineClose0(engine);
    if (app) FwpmFreeMemory0((void **)&app);
    LocalFree(descriptor);
    LocalFree(sid);
    puts(install ? "Installed Chromium web policy" : "Removed Chromium web policy");
    return 0;
}
