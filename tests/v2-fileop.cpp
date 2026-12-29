// Replicate Chromium's Win32 download moves without using a browser profile.
// Build: g++ -Os -s -static -municode tests/v2-fileop.cpp -lole32 -lshell32 -luuid -o fileop.exe
#include <windows.h>
#include <shobjidl.h>
#include <cstdio>
#include <cwchar>
#include <cstring>

static bool record(const char* step, HRESULT hr) {
    std::printf("%s=0x%08lx\n", step, (unsigned long)hr);
    std::fflush(stdout);
    return SUCCEEDED(hr);
}

// Report only module-relative call sites from our own failure callback.
static void error_context() {
    static bool shown = false;
    if (shown) return;
    shown = true;
    void* frames[32];
    const USHORT count = CaptureStackBackTrace(1,32,frames,nullptr);
    for (USHORT i=0; i<count; ++i) {
        MEMORY_BASIC_INFORMATION m;
        char path[MAX_PATH] = {};
        if (VirtualQuery(frames[i],&m,sizeof m) && m.Type==MEM_IMAGE &&
            GetModuleFileNameA((HMODULE)m.AllocationBase,path,MAX_PATH)<MAX_PATH) {
            const char* leaf = std::strrchr(path,'\\');
            if (leaf) std::printf("%s+0x%llx\n",leaf+1,(uintptr_t)frames[i]-(uintptr_t)m.AllocationBase);
        }
    }
}

// Observe one delayed dependency in this process. No library loads or hooks.
static void sync_root_provider(const char* stage) {
    auto base = reinterpret_cast<const BYTE*>(GetModuleHandleW(L"Windows.Storage.dll"));
    if (!base) return;
    auto dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
    auto nt = reinterpret_cast<const IMAGE_NT_HEADERS*>(base + dos->e_lfanew);
    auto dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_DELAY_IMPORT];
    auto table = reinterpret_cast<PCIMAGE_DELAYLOAD_DESCRIPTOR>(base + dir.VirtualAddress);
    for (size_t i = 0; i < dir.Size / sizeof(*table) && table[i].DllNameRVA; ++i) {
        auto& d = table[i];
        if (!(d.Attributes.AllAttributes & 1) || !d.ImportNameTableRVA || !d.ImportAddressTableRVA) continue;
        auto names = reinterpret_cast<const IMAGE_THUNK_DATA*>(base + d.ImportNameTableRVA);
        auto imports = reinterpret_cast<const IMAGE_THUNK_DATA*>(base + d.ImportAddressTableRVA);
        for (size_t j = 0; names[j].u1.AddressOfData; ++j) {
            if (IMAGE_SNAP_BY_ORDINAL(names[j].u1.Ordinal)) continue;
            auto name = reinterpret_cast<const IMAGE_IMPORT_BY_NAME*>(base + names[j].u1.AddressOfData)->Name;
            if (std::strcmp(name,"FECommon_CSyncRootManager_CreateInstance")) continue;
            auto addr = reinterpret_cast<const void*>(imports[j].u1.Function);
            MEMORY_BASIC_INFORMATION m;
            char path[MAX_PATH] = {};
            if (VirtualQuery(addr,&m,sizeof m) && m.Type==MEM_IMAGE &&
                GetModuleFileNameA((HMODULE)m.AllocationBase,path,MAX_PATH)<MAX_PATH) {
                const char* leaf = std::strrchr(path,'\\');
                if (leaf) std::printf("%s %s!%s=%s+0x%llx\n",stage,base+d.DllNameRVA,name,leaf+1,
                                      (uintptr_t)addr-(uintptr_t)m.AllocationBase);
            }
            return;
        }
    }
    std::printf("%s sync root import not present\n",stage);
}

static HRESULT perform(IFileOperation* op) {
    sync_root_provider("before");
    HRESULT hr = op->PerformOperations();
    sync_root_provider("after");
    return hr;
}

enum class Mode { Chromium, DefaultAcl, Copy, Win32 };

struct Progress final : IFileOperationProgressSink {
    LONG refs = 1;
    HRESULT result = S_OK;
    ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&refs); }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG n = InterlockedDecrement(&refs);
        if (!n) delete this;
        return n;
    }
    STDMETHODIMP QueryInterface(REFIID iid, void** out) override {
        *out = nullptr;
        if (iid != IID_IUnknown && iid != IID_IFileOperationProgressSink) return E_NOINTERFACE;
        *out = static_cast<IFileOperationProgressSink*>(this);
        AddRef();
        return S_OK;
    }
    STDMETHODIMP FinishOperations(HRESULT hr) override {
        record("FinishOperations", hr);
        if (SUCCEEDED(result)) result = hr;
        return S_OK;
    }
    STDMETHODIMP PostMoveItem(DWORD,IShellItem*,IShellItem*,LPCWSTR,HRESULT hr,IShellItem*) override {
        if (FAILED(hr)) error_context();
        record("PostMoveItem", hr);
        if (SUCCEEDED(result)) result = hr;
        return S_OK;
    }
    STDMETHODIMP StartOperations() override { return S_OK; }
    STDMETHODIMP PreMoveItem(DWORD,IShellItem*,IShellItem*,LPCWSTR) override { return S_OK; }
    STDMETHODIMP UpdateProgress(UINT,UINT) override { return S_OK; }
    STDMETHODIMP ResetTimer() override { return S_OK; }
    STDMETHODIMP PauseTimer() override { return S_OK; }
    STDMETHODIMP ResumeTimer() override { return S_OK; }
    STDMETHODIMP PreRenameItem(DWORD,IShellItem*,LPCWSTR) override { return E_NOTIMPL; }
    STDMETHODIMP PostRenameItem(DWORD,IShellItem*,LPCWSTR,HRESULT,IShellItem*) override { return E_NOTIMPL; }
    STDMETHODIMP PreCopyItem(DWORD,IShellItem*,IShellItem*,LPCWSTR) override { return S_OK; }
    STDMETHODIMP PostCopyItem(DWORD,IShellItem*,IShellItem*,LPCWSTR,HRESULT hr,IShellItem*) override {
        record("PostCopyItem", hr);
        if (SUCCEEDED(result)) result = hr;
        return S_OK;
    }
    STDMETHODIMP PreDeleteItem(DWORD,IShellItem*) override { return E_NOTIMPL; }
    STDMETHODIMP PostDeleteItem(DWORD,IShellItem*,HRESULT,IShellItem*) override { return E_NOTIMPL; }
    STDMETHODIMP PreNewItem(DWORD,IShellItem*,LPCWSTR) override { return E_NOTIMPL; }
    STDMETHODIMP PostNewItem(DWORD,IShellItem*,LPCWSTR,LPCWSTR,DWORD,HRESULT,IShellItem*) override { return E_NOTIMPL; }
};

static bool move_file(const wchar_t* src, const wchar_t* folder, const wchar_t* name, Mode mode) {
    IShellItem *from = nullptr, *to = nullptr;
    IFileOperation* op = nullptr;
    Progress* progress = new Progress;
    BOOL aborted = TRUE;
    DWORD flags = FOF_NO_UI | FOFX_EARLYFAILURE;
    if (mode != Mode::DefaultAcl) flags |= FOF_NOCOPYSECURITYATTRIBS;
    bool ok = record("SHCreateItemFromParsingName.file", SHCreateItemFromParsingName(src,nullptr,IID_PPV_ARGS(&from))) &&
        record("SHCreateItemFromParsingName.folder", SHCreateItemFromParsingName(folder,nullptr,IID_PPV_ARGS(&to))) &&
        record("CoCreateInstance.FileOperation", CoCreateInstance(CLSID_FileOperation,nullptr,CLSCTX_INPROC_SERVER,IID_PPV_ARGS(&op))) &&
        record("SetOperationFlags", op->SetOperationFlags(flags)) &&
        (mode == Mode::Copy ? record("CopyItem", op->CopyItem(from,to,name,progress))
                            : record("MoveItem", op->MoveItem(from,to,name,progress))) &&
        record("PerformOperations", perform(op)) &&
        record("GetAnyOperationsAborted", op->GetAnyOperationsAborted(&aborted)) &&
        SUCCEEDED(progress->result) && !aborted;
    if (!ok) {
        IErrorInfo* error = nullptr;
        HRESULT hr = GetErrorInfo(0,&error);
        record("GetErrorInfo",hr);
        if (error) {
            GUID g;
            wchar_t guid[40];
            if (SUCCEEDED(error->GetGUID(&g)) && StringFromGUID2(g,guid,40)) std::printf("interface=%ls\n",guid);
            error->Release();
        }
    }
    if (op) op->Release();
    if (to) to->Release();
    if (from) from->Release();
    progress->Release();
    return ok;
}

static bool test_file(const wchar_t* path, bool write) {
    HANDLE file = CreateFileW(path, write ? GENERIC_WRITE : GENERIC_READ, FILE_SHARE_READ|FILE_SHARE_DELETE,
                              nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) return record("open", HRESULT_FROM_WIN32(GetLastError()));
    char data[] = "Core download";
    char got[sizeof data] = {};
    DWORD n = 0;
    BOOL ok = write ? WriteFile(file,data,sizeof data-1,&n,nullptr) : ReadFile(file,got,sizeof got,&n,nullptr);
    HRESULT hr = ok ? S_OK : HRESULT_FROM_WIN32(GetLastError());
    CloseHandle(file);
    if (ok && (n != sizeof data-1 || (!write && std::strcmp(data,got)))) hr = E_FAIL;
    return record(write ? "write" : "verify", hr);
}

static bool probe(const wchar_t* source_dir, const wchar_t* dest, const wchar_t* name, Mode mode=Mode::Chromium) {
    wchar_t src[MAX_PATH], dst[MAX_PATH];
    if (std::swprintf(dst,MAX_PATH,L"%ls\\%ls",dest,name) < 0) return false;
    if (!GetTempFileNameW(source_dir,L"cv2",0,src)) return record("tempFile",HRESULT_FROM_WIN32(GetLastError()));
    bool ok = test_file(src,true);
    if (ok) {
        if (mode == Mode::Win32) {
            ok = record("MoveFileExW",MoveFileExW(src,dst,0) ? S_OK : HRESULT_FROM_WIN32(GetLastError()));
        } else {
            ok = move_file(src,dest,name,mode);
        }
    }
    std::printf("sourceExists=%d targetExists=%d\n",GetFileAttributesW(src)!=INVALID_FILE_ATTRIBUTES,
                GetFileAttributesW(dst)!=INVALID_FILE_ATTRIBUTES);
    if (ok) ok = test_file(dst,false);
    if (!DeleteFileW(src) && GetLastError()!=ERROR_FILE_NOT_FOUND) ok = false;
    if (!DeleteFileW(dst) && GetLastError()!=ERROR_FILE_NOT_FOUND) ok = false;
    return ok;
}

int wmain(int argc, wchar_t** argv) {
    SetErrorMode(SEM_FAILCRITICALERRORS|SEM_NOGPFAULTERRORBOX);
    wchar_t temp[MAX_PATH], dest[MAX_PATH], guid[40], parent[MAX_PATH];
    DWORD nt = GetTempPathW(MAX_PATH,temp);
    DWORD np = argc == 2 ? GetFullPathNameW(argv[1],MAX_PATH,parent,nullptr) : nt;
    if (!nt || nt >= MAX_PATH-16 || !np || np >= MAX_PATH-80 || argc > 2) return 2;
    GUID id;
    if (FAILED(CoCreateGuid(&id)) || !StringFromGUID2(id,guid,40)) return 2;
    const wchar_t* base = argc == 2 ? parent : temp;
    const wchar_t* sep = base[np - 1] == L'\\' ? L"" : L"\\";
    if (std::swprintf(dest,MAX_PATH,L"%ls%lsCoreProbe-%ls",base,sep,guid)<0) return 2;
    if (!CreateDirectoryW(dest,nullptr)) {record("createTemporaryDirectory",HRESULT_FROM_WIN32(GetLastError())); return 2;}
    bool sta = record("CoInitializeEx",CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED));
    std::puts("TEMP -> download directory");
    bool a = probe(temp,dest,L"probe.crdownload");
    std::puts("same-directory rename");
    bool b = probe(dest,dest,L"probe.txt");
    if (!a || !b) {
        std::puts("diagnostic only, same-directory move without FOF_NOCOPYSECURITYATTRIBS");
        probe(dest,dest,L"move.txt",Mode::DefaultAcl);
        std::puts("diagnostic only, shell copy with Chromium flags");
        probe(dest,dest,L"copy.txt",Mode::Copy);
        std::puts("diagnostic only, Win32 rename");
        probe(dest,dest,L"rename.txt",Mode::Win32);
    }
    if (sta) CoUninitialize();
    bool clean = RemoveDirectoryW(dest);
    std::printf("temp=%d sameDir=%d cleaned=%d\n",a,b,clean);
    return sta && a && b && clean ? 0 : 1;
}
