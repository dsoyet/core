// cl /nologo /O1 /MT /EHsc /std:c++17 /W4 /WX /Brepro /Fo:dist/v27/v27-etw.obj /Fe:dist/v27/v27-etw.exe tests/v27-etw.cpp advapi32.lib
// Disposable Validation OS lab only. As SSH Administrator, place the lab ID (32 lowercase hex
// digits) in C:\Core\v27-etw-<id>.lab and run C:\Core\v27-etw.exe <seconds> <id>.
// To finish early create C:\Core\v27-etw-<id>.stop. No ETL, registry or file writes.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <evntrace.h>
#include <evntcons.h>
#include <cstddef>
#include <cstdlib>
#include <cstdint>
#include <cstdio>
#include <cwchar>

// Pinned Venera umd/common/device_memory.cpp. Reports are emitted at Present, not on allocation.
// Byte counts are snapshots. The D3D11 pool belongs to the presenting device, D3D12 reports
// unavailable pool counters as zero. Silence never means the process released its memory.
constexpr GUID provider = {0xc9b4c00a,0x01bd,0x4a11,{0xb5,0x49,0xd7,0x3a,0xc3,0xf0,0x55,0xee}};
struct Memory {
    uint32_t api, reserved;
    uint64_t total, allocated, used;
};
static_assert(sizeof(Memory) == 32);
struct Sample {
    DWORD pid;
    uint64_t utcMs, elapsedMs, samples;
    Memory data;
    bool dirty;
};

static SRWLOCK lock = SRWLOCK_INIT;
static Sample rows[256];
static unsigned count;
static uint64_t events, rejected, start;
static volatile LONG cancel, stopped;

static bool lab(const wchar_t *id, wchar_t (&stop)[MAX_PATH]) {
    wchar_t exe[MAX_PATH], host[256], user[256], marker[MAX_PATH];
    DWORD n = _countof(host), m = _countof(user);
    const DWORD length = GetModuleFileNameW(nullptr, exe, _countof(exe));
    if (!length || length >= _countof(exe) || _wcsicmp(exe, L"C:\\Core\\v27-etw.exe") ||
        !GetComputerNameW(host, &n) || (_wcsicmp(host, L"minwinpc") && _wcsnicmp(host, L"MVOS", 4)) ||
        !GetUserNameW(user, &m) || _wcsicmp(user, L"Administrator") ||
        GetFileAttributesW(L"C:\\Windows\\System32\\02a7ca91-1148-b2c2-1dde-e3241a2125aa_winvos-graphics.dll") == INVALID_FILE_ATTRIBUTES ||
        GetFileAttributesW(L"C:\\Windows\\explorer.exe") != INVALID_FILE_ATTRIBUTES ||
        wcslen(id) != 32 || wcsspn(id, L"0123456789abcdef") != 32) return false;
    swprintf_s(marker, L"C:\\Core\\v27-etw-%ls.lab", id);
    swprintf_s(stop, L"C:\\Core\\v27-etw-%ls.stop", id);
    if (GetFileAttributesW(stop) != INVALID_FILE_ATTRIBUTES || GetLastError() != ERROR_FILE_NOT_FOUND) return false;
    HANDLE file = CreateFileW(marker, GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING,
                              FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
    if (file == INVALID_HANDLE_VALUE) return false;
    char text[35];
    DWORD size = 0;
    BOOL ok = ReadFile(file, text, sizeof text, &size, nullptr);
    CloseHandle(file);
    if (!ok || size < 32 || size > 34) return false;
    for (unsigned i = 0; i < 32; ++i) if (text[i] != id[i]) return false;
    return size == 32 || (size == 33 && text[32] == '\n') ||
           (size == 34 && text[32] == '\r' && text[33] == '\n');
}

static void WINAPI record(EVENT_RECORD *event) {
    const auto &h = event->EventHeader;
    if (!IsEqualGUID(h.ProviderId, provider) || h.EventDescriptor.Id != 1) return;
    Memory data{};
    if (event->UserDataLength == sizeof data) memcpy(&data, event->UserData, sizeof data);
    AcquireSRWLockExclusive(&lock);
    unsigned i = 0;
    while (i < count && (rows[i].pid != h.ProcessId || rows[i].data.api != data.api)) ++i;
    if (i == _countof(rows) || (data.api != 11 && data.api != 12) || data.reserved) {
        ++rejected;
    } else {
        if (i == count) ++count;
        // ProcessTrace converts QPC to system FILETIME unless RAW_TIMESTAMP is requested.
        uint64_t utcMs = uint64_t(h.TimeStamp.QuadPart) / 10000 - 11644473600000ULL;
        rows[i] = {h.ProcessId, utcMs, GetTickCount64() - start, rows[i].samples + 1, data, true};
        ++events;
    }
    ReleaseSRWLockExclusive(&lock);
}

static bool report(bool heartbeat) {
    Sample batch[_countof(rows)];
    unsigned n = 0;
    AcquireSRWLockExclusive(&lock);
    for (unsigned i = 0; i < count; ++i) {
        if (rows[i].dirty) batch[n++] = rows[i];
        rows[i].dirty = false;
    }
    const auto seen = events;
    ReleaseSRWLockExclusive(&lock);
    for (unsigned i = 0; i < n; ++i) {
        const auto &r = batch[i];
        printf("{\"type\":\"sample\",\"pid\":%lu,\"api\":%u,\"utcMs\":%llu,\"elapsedMs\":%llu,"
               "\"samples\":%llu,\"total\":%llu,\"allocated\":%llu,\"used\":%llu}\n",
               r.pid, r.data.api, r.utcMs, r.elapsedMs, r.samples, r.data.total, r.data.allocated, r.data.used);
    }
    if (!n && heartbeat)
        printf("{\"type\":\"idle\",\"elapsedMs\":%llu,\"events\":%llu}\n", GetTickCount64() - start, seen);
    return !fflush(stdout) && !ferror(stdout);
}

static BOOL WINAPI interrupt(DWORD code) {
    InterlockedExchange(&cancel, 1);
    if (code != CTRL_C_EVENT && code != CTRL_BREAK_EVENT)
        for (int i = 0; i < 40 && !InterlockedCompareExchange(&stopped, 0, 0); ++i) Sleep(100);
    return TRUE;
}

static DWORD WINAPI consume(void *trace) {
    return ProcessTrace(static_cast<TRACEHANDLE *>(trace), 1, nullptr, nullptr);
}

struct Properties {
    EVENT_TRACE_PROPERTIES p;
    wchar_t name[128];
    Properties() : p{}, name{} {
        p.Wnode.BufferSize = sizeof(*this);
        p.Wnode.Flags = WNODE_FLAG_TRACED_GUID;
        p.Wnode.ClientContext = 1;
        p.LogFileMode = EVENT_TRACE_REAL_TIME_MODE;
        p.BufferSize = 4;
        p.MinimumBuffers = 4;
        p.FlushTimer = 1;
        p.LoggerNameOffset = offsetof(Properties, name);
    }
};

int wmain(int argc, wchar_t **argv) {
    wchar_t stop[MAX_PATH], name[128];
    const DWORD seconds = argc == 3 ? wcstoul(argv[1], nullptr, 10) : 0;
    if (seconds < 1 || seconds > 86400 || wcsspn(argv[1], L"0123456789") != wcslen(argv[1]) ||
        !lab(argv[2], stop)) {
        puts("{\"type\":\"summary\",\"status\":\"error\",\"stage\":\"lab-or-arguments\"}");
        return 1;
    }
    swprintf_s(name, L"Core.Venera.%ls.%lu", argv[2], GetCurrentProcessId());
    SetConsoleCtrlHandler(interrupt, TRUE);
    TRACEHANDLE session{}, trace = INVALID_PROCESSTRACE_HANDLE;
    HANDLE worker = nullptr;
    Properties props, final;
    start = GetTickCount64();
    const char *stage = "start";
    DWORD err = StartTraceW(&session, name, &props.p);
    if (!err) {
        // Stop only this successfully created session, even when provider setup fails.
        EVENT_FILTER_EVENT_ID filter{TRUE, 0, 1, {1}};
        EVENT_FILTER_DESCRIPTOR desc{reinterpret_cast<ULONGLONG>(&filter), sizeof filter, EVENT_FILTER_TYPE_EVENT_ID};
        ENABLE_TRACE_PARAMETERS params{};
        params.Version = ENABLE_TRACE_PARAMETERS_VERSION_2;
        params.EnableFilterDesc = &desc;
        params.FilterDescCount = 1;
        stage = "enable";
        err = EnableTraceEx2(session, &provider, EVENT_CONTROL_CODE_ENABLE_PROVIDER,
                             TRACE_LEVEL_INFORMATION, ~0ULL, 0, 3000, &params);
        EVENT_TRACE_LOGFILEW log{};
        if (!err) {
            stage = "open";
            log.LoggerName = name;
            log.ProcessTraceMode = PROCESS_TRACE_MODE_REAL_TIME | PROCESS_TRACE_MODE_EVENT_RECORD;
            log.EventRecordCallback = record;
            trace = OpenTraceW(&log);
            if (trace == INVALID_PROCESSTRACE_HANDLE) err = GetLastError();
        }
        if (!err) {
            stage = "consume";
            worker = CreateThread(nullptr, 0, consume, &trace, 0, nullptr);
            if (!worker) err = GetLastError();
        }
        if (worker) {
            printf("{\"type\":\"start\",\"seconds\":%lu,\"intervalMs\":15000,\"session\":\"%ls\"}\n", seconds, name);
            if (fflush(stdout) || ferror(stdout)) err = ERROR_WRITE_FAULT;
            auto next = start + 15000;
            while (!err && !InterlockedCompareExchange(&cancel, 0, 0)) {
                auto now = GetTickCount64();
                if (now - start >= seconds * 1000ULL || GetFileAttributesW(stop) != INVALID_FILE_ATTRIBUTES) break;
                if (now >= next) {
                    if (!report(true)) err = ERROR_WRITE_FAULT;
                    next = now + 15000;
                }
                if (WaitForSingleObject(worker, 500) != WAIT_TIMEOUT) {
                    if (!GetExitCodeThread(worker, &err) || !err) err = ERROR_OPERATION_ABORTED;
                }
            }
        }
        const auto result = ControlTraceW(session, nullptr, &final.p, EVENT_TRACE_CONTROL_STOP);
        InterlockedExchange(&stopped, 1);
        if (!err && result) { stage = "stop"; err = result; }
        if (worker && !result && WaitForSingleObject(worker, 5000) != WAIT_OBJECT_0 && !err)
            err = ERROR_TIMEOUT;
        if (trace != INVALID_PROCESSTRACE_HANDLE) CloseTrace(trace);
        if (worker) {
            if (WaitForSingleObject(worker, 3000) != WAIT_OBJECT_0) {
                puts("{\"type\":\"summary\",\"status\":\"error\",\"stage\":\"consumer-timeout\"}");
                fflush(stdout);
                ExitProcess(1);
            }
            if (!err && !GetExitCodeThread(worker, &err)) err = GetLastError();
            CloseHandle(worker);
        }
    }
    InterlockedExchange(&stopped, 1);
    if (!report(false) && !err) err = ERROR_WRITE_FAULT;
    if ((final.p.EventsLost || final.p.RealTimeBuffersLost || rejected) && !err) {
        stage = "incomplete";
        err = ERROR_INVALID_DATA;
    }
    const char *status = err ? "error" : events ? "ok" : "no-events";
    printf("{\"type\":\"summary\",\"status\":\"%s\",\"stage\":\"%s\",\"error\":%lu,"
           "\"elapsedMs\":%llu,\"events\":%llu,\"lost\":%lu,\"lostBuffers\":%lu,\"rejected\":%llu}\n",
           status, err ? stage : "done", err, GetTickCount64() - start, events, final.p.EventsLost,
           final.p.RealTimeBuffersLost, rejected);
    if (fflush(stdout) || ferror(stdout) || err) return 1;
    return events ? 0 : 3;
}
