// Windows host, SDK 26100. WDDM budget groups include system RAM in "local" on UMA.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winternl.h>
#include <dxgi.h>
#include <d3dkmthk.h>
#include <wrl/client.h>
#include <stdio.h>
#include <vector>

using Microsoft::WRL::ComPtr;

struct Group {
    UINT64 committed, allocations, resident, usage;

    void print(bool budget) const {
        printf("{\"committedBytes\":%llu,\"allocations\":%llu,\"adapterResidentBytes\":%llu",
               committed, allocations, resident);
        if (budget) printf(",\"usageBytes\":%llu", usage);
        printf("}");
    }
};

static bool query(D3DKMT_QUERYSTATISTICS &q) {
    NTSTATUS status = D3DKMTQueryStatistics(&q);
    if (status < 0)
        fprintf(stderr, "D3DKMT query %u failed: 0x%08lx\n", (UINT)q.Type, (ULONG)status);
    return status >= 0;
}

struct Sample {
    DXGI_ADAPTER_DESC1 desc;
    Group groups[2], unclassified;

    bool measure(HANDLE process) {
        D3DKMT_QUERYSTATISTICS q = {};
        q.AdapterLuid = desc.AdapterLuid;
        q.Type = D3DKMT_QUERYSTATISTICS_ADAPTER;
        if (!query(q)) return false;
        ULONG count = q.QueryResult.AdapterInformation.NbSegments;
        for (ULONG id = 0; id < count; ++id) {
            q.Type = D3DKMT_QUERYSTATISTICS_SEGMENT;
            q.hProcess = nullptr;
            q.QuerySegment.SegmentId = id;
            if (!query(q)) return false;
            auto &segment = q.QueryResult.SegmentInformation;
            auto i = segment.SegmentProperties.SegmentGroup;
            Group &group = i < ARRAYSIZE(groups) ? groups[i] : unclassified;
            // Only the adapter-wide segment has a resident byte count.
            group.resident += segment.BytesResident;
            q.Type = D3DKMT_QUERYSTATISTICS_PROCESS_SEGMENT;
            q.hProcess = process;
            q.QueryProcessSegment.SegmentId = id;
            if (!query(q)) return false;
            auto &info = q.QueryResult.ProcessSegmentInformation;
            group.committed += info.BytesCommitted;
            group.allocations += info.VideoMemory.AllocsCommitted;
        }
        for (unsigned i = 0; i < ARRAYSIZE(groups); ++i) {
            q.Type = D3DKMT_QUERYSTATISTICS_PROCESS_SEGMENT_GROUP;
            q.hProcess = process;
            q.QueryProcessSegmentGroup = D3DKMT_MEMORY_SEGMENT_GROUP(i);
            if (!query(q)) return false;
            groups[i].usage = q.QueryResult.ProcessSegmentGroupInformation.Usage;
        }
        return count > 0;
    }

    void print() const {
        printf("{\"vendor\":\"%s\",\"luid\":\"0x%08lx_0x%08lx\",\"local\":",
               desc.VendorId == 0x10de ? "NVIDIA" : "Intel",
               (ULONG)desc.AdapterLuid.HighPart, desc.AdapterLuid.LowPart);
        groups[0].print(true);
        printf(",\"nonlocal\":");
        groups[1].print(true);
        printf(",\"unclassified\":");
        unclassified.print(false);
        printf("}");
    }
};

static bool collect(HANDLE process, bool nvidiaOnly, std::vector<Sample> &samples) {
    wchar_t path[MAX_PATH];
    DWORD length = ARRAYSIZE(path);
    if (!QueryFullProcessImageNameW(process, 0, path, &length)) return false;
    auto name = wcsrchr(path, L'\\');
    if (!name || _wcsicmp(name + 1, L"qemu-system-x86_64.exe")) return false;

    ComPtr<IDXGIFactory1> factory;
    if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(&factory)))) return false;
    for (UINT i = 0; ; ++i) {
        ComPtr<IDXGIAdapter1> adapter;
        HRESULT hr = factory->EnumAdapters1(i, &adapter);
        if (hr == DXGI_ERROR_NOT_FOUND) break;
        Sample s = {};
        if (FAILED(hr) || FAILED(adapter->GetDesc1(&s.desc))) return false;
        if (s.desc.VendorId != 0x10de && (nvidiaOnly || s.desc.VendorId != 0x8086)) continue;
        if (!s.measure(process)) return false;
        samples.push_back(s);
    }
    DWORD code;
    return !samples.empty() && GetExitCodeProcess(process, &code) && code == STILL_ACTIVE;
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
