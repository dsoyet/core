#include "gpu-memory.h"

static bool collect(HANDLE process, bool nvidiaOnly, std::vector<Sample> &samples) {
    wchar_t path[MAX_PATH];
    DWORD length = ARRAYSIZE(path);
    if (!QueryFullProcessImageNameW(process, 0, path, &length)) return false;
    auto name = wcsrchr(path, L'\\');
    if (!name || _wcsicmp(name + 1, L"qemu-system-x86_64.exe")) return false;

    if (!enumerateAdapters(nvidiaOnly, samples)) return false;
    for (auto &sample : samples) if (!sample.measure(process)) return false;
    DWORD code;
    return GetExitCodeProcess(process, &code) && code == STILL_ACTIVE;
}

int main(int argc, char **argv) {
    char *end = nullptr;
    bool nvidiaOnly = argc == 3 && !strcmp(argv[2], "nvidia");
    DWORD pid = (argc == 2 || nvidiaOnly) ? strtoul(argv[1], &end, 10) : 0;
    if (!pid || *end) return 2;
    HANDLE process = OpenProcess(PROCESS_QUERY_INFORMATION, FALSE, pid);
    if (!process) return 2;
    std::vector<Sample> samples;
    bool ok = collect(process, nvidiaOnly, samples);
    CloseHandle(process);
    if (!ok) return 1;
    printf("{\"pid\":%lu,\"adapters\":[", pid);
    for (size_t i = 0; i < samples.size(); ++i) {
        if (i) printf(",");
        samples[i].print();
    }
    puts("]}");
}
