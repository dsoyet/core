// x64 host. Build from repo root with the Windows SDK 26100 environment.
// cl /nologo /O2 /MT /EHsc /W4 /WX /Fo:dist\meter.obj /Fe:dist\meter.exe tests\v27-meter.cpp user32.lib dxgi.lib gdi32.lib ntdll.lib
// meter.exe PID NEW_FILE.jsonl [intervalMs]
// cpuPercent uses one logical CPU = 100. ageMs starts at process creation.
// Null means a counter was unavailable. Only adapterResidentBytes is adapter-wide.
#include "gpu-memory.h"
#include <psapi.h>
#include <string>
#include <map>
#include <future>

static void quote(const std::wstring &s) {
    putchar('"');
    for (wchar_t c : s) {
        if (c < 32 || c >= 127 || c == '"' || c == '\\')
            printf("\\u%04x", unsigned(c));
        else putchar(c);
    }
    putchar('"');
}

// x64 NT ObjectTypesInformation and ProcessHandleInformation. Resolve type names
// once. No system handle enumeration and no duplication of target handles.
struct Type {
    UNICODE_STRING name;
    ULONG stats[13];
    GENERIC_MAPPING mapping;
    ULONG access;
    BYTE security, maintain, index, reserved;
    ULONG pool[3];
};
struct Entry {
    ULONG_PTR handle, references, pointers;
    ULONG access, type, flags, reserved;
};
static_assert(sizeof(Type) == 104 && sizeof(Entry) == 40, "Requires x64 Windows");
using Names = std::map<ULONG, std::wstring>;

static Names typeNames() {
    std::vector<BYTE> buf(128 * 1024);
    ULONG used = 0;
    if (NtQueryObject(nullptr, OBJECT_INFORMATION_CLASS(3), buf.data(), ULONG(buf.size()), &used) < 0 ||
        used < sizeof(ULONG) || used > buf.size()) return {};
    Names names;
    size_t pos = 8;
    ULONG count = *reinterpret_cast<ULONG*>(buf.data());
    for (ULONG i = 0; i < count; ++i) {
        if (pos + sizeof(Type) > used) return {};
        auto type = reinterpret_cast<Type*>(buf.data() + pos);
        const auto &name = type->name;
        pos += sizeof(Type);
        if (name.Length > name.MaximumLength || pos + name.MaximumLength > used ||
            reinterpret_cast<BYTE*>(name.Buffer) != buf.data() + pos) return {};
        names.emplace(type->index, std::wstring(name.Buffer, name.Length / sizeof(wchar_t)));
        pos = (pos + name.MaximumLength + 7) & ~size_t(7);
    }
    return names;
}

static void handles(HANDLE process, const Names &names) {
    static std::vector<BYTE> buf(128 * 1024);
    ULONG used = 0;
    NTSTATUS status;
    for (;;) {
        status = NtQueryInformationProcess(process, PROCESSINFOCLASS(51), buf.data(), ULONG(buf.size()), &used);
        if (status >= 0 || used <= buf.size() || used > 64 * 1024 * 1024) break;
        buf.resize(used + 4096);
    }
    const auto count = *reinterpret_cast<ULONG_PTR*>(buf.data());
    if (status < 0 || used < 16 || used > buf.size() || count > (used - 16) / sizeof(Entry)) {
        DWORD total;
        if (GetProcessHandleCount(process, &total)) printf(",\"handles\":%lu", total);
        else printf(",\"handles\":null");
        printf(",\"handleTypes\":null,\"handleStatus\":\"0x%08lx\"", ULONG(status));
        return;
    }
    const auto entries = reinterpret_cast<Entry*>(buf.data() + 16);
    std::map<ULONG, ULONG> counts;
    for (size_t i = 0; i < count; ++i) ++counts[entries[i].type];
    printf(",\"handles\":%zu,\"handleTypes\":{", count);
    bool comma = false;
    for (auto &pair : counts) {
        if (comma) putchar(',');
        comma = true;
        auto name = names.find(pair.first);
        if (name == names.end()) printf("\"type%lu\"", pair.first);
        else quote(name->second);
        printf(":%lu", pair.second);
    }
    putchar('}');
}

struct Window {
    HWND hwnd;
    WCHAR cls[256];
    POINT origin;
    RECT client;
    BOOL minimized;
};
struct WindowList {
    DWORD pid;
    std::vector<Window> visible;
    static BOOL CALLBACK inspect(HWND hwnd, LPARAM param) {
        auto &state = *reinterpret_cast<WindowList*>(param);
        DWORD owner = 0;
        GetWindowThreadProcessId(hwnd, &owner);
        if (owner != state.pid || !IsWindowVisible(hwnd) || GetWindow(hwnd, GW_OWNER)) return TRUE;
        Window w{};
        w.hwnd = hwnd;
        w.minimized = IsIconic(hwnd);
        if (GetClientRect(hwnd, &w.client) && ClientToScreen(hwnd, &w.origin) &&
            GetClassNameW(hwnd, w.cls, ARRAYSIZE(w.cls))) state.visible.push_back(w);
        return TRUE;
    }
    void print() {
        printf(",\"windows\":");
        if (!EnumWindows(inspect, reinterpret_cast<LPARAM>(this))) { printf("null"); return; }
        putchar('[');
        for (auto &w : visible) {
            if (&w != visible.data()) putchar(',');
            printf("{\"hwnd\":\"0x%p\",\"class\":", w.hwnd);
            quote(w.cls);
            printf(",\"x\":%ld,\"y\":%ld,\"width\":%ld,\"height\":%ld,\"minimized\":%s}",
                   w.origin.x, w.origin.y, w.client.right, w.client.bottom, w.minimized ? "true" : "false");
        }
        putchar(']');
    }
};

static void modules(HANDLE process) {
    HMODULE list[1024];
    DWORD bytes;
    printf(",\"sdlModules\":");
    if (!EnumProcessModules(process, list, sizeof list, &bytes) || bytes > sizeof list || !bytes) {
        printf("null"); return;
    }
    std::vector<std::wstring> sdl;
    for (size_t i = 0; i < bytes / sizeof(HMODULE); ++i) {
        WCHAR name[MAX_PATH];
        DWORD n = GetModuleBaseNameW(process, list[i], name, ARRAYSIZE(name));
        if (!n || n >= ARRAYSIZE(name)) { printf("null"); return; }
        if (FindStringOrdinal(FIND_FROMSTART, name, int(n), L"sdl", 3, TRUE) >= 0) sdl.emplace_back(name);
    }
    putchar('[');
    for (auto &name : sdl) {
        if (&name != sdl.data()) putchar(',');
        quote(name);
    }
    printf("],\"modules\":%zu", bytes / sizeof(HMODULE));
}

static ULONGLONG filetime(FILETIME t) {
    return (ULONGLONG(t.dwHighDateTime) << 32) | t.dwLowDateTime;
}

static DWORD number(const wchar_t *text) {
    WCHAR *end = nullptr;
    unsigned long long value = wcstoull(text, &end, 10);
    return !*end && value <= MAXDWORD ? DWORD(value) : 0;
}

int wmain(int argc, wchar_t **argv) {
    DWORD pid = argc >= 3 && argc <= 4 ? number(argv[1]) : 0;
    DWORD interval = argc == 4 ? number(argv[3]) : 1000;
    if (!pid || interval < 50 || interval > 60000) {
        fputs("Usage: meter.exe PID NEW_FILE.jsonl [intervalMs 50..60000]\n", stderr);
        return 2;
    }
    HANDLE process = OpenProcess(PROCESS_QUERY_INFORMATION | PROCESS_VM_READ | SYNCHRONIZE, FALSE, pid);
    if (!process) { fprintf(stderr, "OpenProcess failed: %lu\n", GetLastError()); return 2; }
    FILE *file;
    if (_wfreopen_s(&file, argv[2], L"wx", stdout)) {
        fputs("Cannot create JSONL file\n", stderr); return 2;
    }
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    auto names = typeNames();
    std::vector<Sample> adapters;
    // Cold DXGI enumeration can take seconds. Keep sampling the boot window.
    auto gpu = std::async(std::launch::async, [] {
        std::vector<Sample> result;
        if (!enumerateAdapters(false, result)) result.clear();
        return result;
    });
    const auto start = GetTickCount64();
    ULONGLONG next = start, prevTime = 0, prevCpu = 0;
    while (WaitForSingleObject(process, 0) == WAIT_TIMEOUT) {
        const auto now = GetTickCount64();
        FILETIME created, ended, user, kernel, wall;
        GetSystemTimePreciseAsFileTime(&wall);
        if (!GetProcessTimes(process, &created, &ended, &kernel, &user)) return 1;
        auto cpu = filetime(user) + filetime(kernel);
        printf("{\"pid\":%lu,\"elapsedMs\":%llu,\"ageMs\":%llu,\"cpu100ns\":%llu,\"cpuPercent\":",
               pid, now - start, (filetime(wall) - filetime(created)) / 10000, cpu);
        if (prevTime && now > prevTime) printf("%.3f", double(cpu - prevCpu) / (100.0 * (now - prevTime)));
        else printf("null");
        prevTime = now;
        prevCpu = cpu;
        PROCESS_MEMORY_COUNTERS_EX m{};
        if (GetProcessMemoryInfo(process, reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&m), sizeof m))
            printf(",\"privateBytes\":%zu,\"workingSetBytes\":%zu", m.PrivateUsage, m.WorkingSetSize);
        else printf(",\"privateBytes\":null,\"workingSetBytes\":null");
        handles(process, names);
        WindowList{pid, {}}.print();
        modules(process);
        if (gpu.valid() && gpu.wait_for(std::chrono::seconds(0)) == std::future_status::ready)
            adapters = gpu.get();
        printf(",\"adapters\":[");
        for (const auto &adapter : adapters) {
            if (&adapter != adapters.data()) putchar(',');
            auto sample = adapter;
            if (sample.measure(process, true)) sample.print();
            else printf("{\"vendor\":\"%s\",\"status\":\"0x%08lx\"}", sample.desc.VendorId == 0x10de ? "NVIDIA" : "Intel", ULONG(sample.status));
        }
        puts("]}");
        if (fflush(file) || ferror(file)) return 1;
        const auto end = GetTickCount64();
        do next += interval; while (next <= end);
        if (WaitForSingleObject(process, DWORD(next - end)) == WAIT_FAILED) return 1;
    }
    DWORD code;
    if (!GetExitCodeProcess(process, &code)) return 1;
    printf("{\"pid\":%lu,\"elapsedMs\":%llu,\"exitCode\":%lu}\n", pid, GetTickCount64() - start, code);
    CloseHandle(process);
    return fflush(file) || ferror(file);
}
