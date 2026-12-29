#define NOMINMAX
#include <windows.h>
#include <d3d12.h>
#ifdef CORE_DXGI_ONLY
#include <dxgi1_4.h>
#include <wrl/client.h>
#else
#include <dawn/native/D3DBackend.h>
#endif
#include <cstdio>
#include <cstring>

using Microsoft::WRL::ComPtr;

static void capabilities(IDXGIAdapter1* adapter) {
    ComPtr<ID3D12Device> device;
    auto hr = D3D12CreateDevice(adapter, D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&device));
    printf("D3D12CreateDevice=0x%08lx venera_d3d12=%d\n", hr,
           GetModuleHandleW(L"venera_d3d12.dll") != nullptr);
    if (FAILED(hr)) return;

    const D3D_FEATURE_LEVEL levels[] = {
        D3D_FEATURE_LEVEL_12_2, D3D_FEATURE_LEVEL_12_1, D3D_FEATURE_LEVEL_12_0,
        D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0
    };
    D3D12_FEATURE_DATA_FEATURE_LEVELS fl{_countof(levels), levels};
    D3D12_FEATURE_DATA_D3D12_OPTIONS options{};
    D3D12_FEATURE_DATA_SHADER_MODEL sm{};
    auto check = [&](auto type, auto& data) {
        return device->CheckFeatureSupport(type, &data, sizeof(data));
    };
    hr = check(D3D12_FEATURE_FEATURE_LEVELS, fl);
    printf("FeatureLevel=0x%x hr=0x%08lx\n", fl.MaxSupportedFeatureLevel, hr);
    hr = check(D3D12_FEATURE_D3D12_OPTIONS, options);
    printf("ResourceBindingTier=%u hr=0x%08lx\n", options.ResourceBindingTier, hr);
    for (int model = D3D_SHADER_MODEL_6_8; model >= D3D_SHADER_MODEL_6_0; --model) {
        sm.HighestShaderModel = static_cast<D3D_SHADER_MODEL>(model);
        hr = check(D3D12_FEATURE_SHADER_MODEL, sm);
        if (hr != E_INVALIDARG) break;
    }
    printf("ShaderModel=0x%x hr=0x%08lx\n", SUCCEEDED(hr) ? sm.HighestShaderModel : 0, hr);
}

#ifndef CORE_DXGI_ONLY
namespace dn = dawn::native;
static void print(wgpu::StringView s) {
    std::string_view str(s);
    if (!str.empty()) fwrite(str.data(), 1, str.size(), stdout);
}

static void enumerate(wgpu::BackendType type, const LUID* luid = nullptr) {
    dn::DawnInstanceDescriptor logging;
    logging.SetLoggingCallback([](wgpu::LoggingType level, wgpu::StringView msg) {
        printf("Dawn log[%u] ", static_cast<unsigned>(level));
        print(msg);
        puts("");
    });
    wgpu::InstanceDescriptor desc{};
    desc.nextInChain = &logging;
    dn::Instance instance(&desc);
    wgpu::RequestAdapterOptions request{};
    request.featureLevel = wgpu::FeatureLevel::Core;
    request.backendType = type;
    dn::d3d::RequestAdapterOptionsLUID filter;
    if (luid) {
        filter.adapterLUID = *luid;
        request.nextInChain = &filter;
    }

    auto adapters = instance.EnumerateAdapters(&request);
    printf("Dawn adapters=%zu\n", adapters.size());
    for (auto& candidate : adapters) {
        wgpu::Adapter adapter(candidate.Get());
        wgpu::AdapterInfo info;
        if (adapter.GetInfo(&info) != wgpu::Status::Success) {
            puts("Adapter.GetInfo failed");
            continue;
        }
        printf("Adapter=%04x:%04x type=%u externalImages=%d device=",
               info.vendorID, info.deviceID, static_cast<unsigned>(info.adapterType),
               candidate.SupportsExternalImages());
        print(info.device);
        printf(" driver=");
        print(info.description);
        puts("");
        if (info.backendType != type || info.adapterType == wgpu::AdapterType::CPU ||
            info.vendorID == 0x1414 || info.vendorID == 0x1ae0) {
            puts("Skipping software or unexpected backend");
            continue;
        }
        auto device = wgpu::Device::Acquire(candidate.CreateDevice());
        printf("CreateDevice=%d\n", bool(device));
        if (device) {
            printf("Toggles:");
            for (auto t : dn::GetTogglesUsed(device.Get())) printf(" %s", t);
            puts("");
            device.Destroy();
        }
    }
}

#endif

int main(int argc, char** argv) {
    setbuf(stdout, nullptr);
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX);
    if (argc != 3 && argc != 4) return 2;
    PROCESS_MITIGATION_BINARY_SIGNATURE_POLICY policy{};
    if (!strcmp(argv[2], "signed")) {
        // Restrict this child only, before any adapter enumeration. No sandbox override.
        policy.MicrosoftSignedOnly = true;
        policy.MitigationOptIn = true;
        if (!SetProcessMitigationPolicy(ProcessSignaturePolicy, &policy, sizeof(policy))) {
            printf("SetProcessMitigationPolicy failed %lu\n", GetLastError());
            return 2;
        }
    }
    if (!GetProcessMitigationPolicy(GetCurrentProcess(), ProcessSignaturePolicy, &policy, sizeof(policy))) return 2;
    DWORD session;
    if (!ProcessIdToSessionId(GetCurrentProcessId(), &session)) return 2;
    printf("Backend=%s SignatureFlags=%lu Session=%lu\n", argv[1], policy.Flags, session);
    if (!strcmp(argv[1], "module") && argc == 4) {
        auto module = LoadLibraryExA(argv[3], nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
        auto error = module ? ERROR_SUCCESS : GetLastError();
        printf("LoadLibraryEx=%lu path=%s\n", error, argv[3]);
        if (module) FreeLibrary(module);
        return 0;
    }
#ifndef CORE_DXGI_ONLY
    if (!strcmp(argv[1], "vulkan")) {
        enumerate(wgpu::BackendType::Vulkan);
        return 0;
    }
#endif
    ComPtr<IDXGIFactory4> factory;
    if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(&factory)))) return 2;
    for (UINT i = 0;; ++i) {
        ComPtr<IDXGIAdapter1> adapter;
        auto hr = factory->EnumAdapters1(i, &adapter);
        if (hr == DXGI_ERROR_NOT_FOUND) break;
        DXGI_ADAPTER_DESC1 info{};
        if (FAILED(hr) || FAILED(adapter->GetDesc1(&info))) return 2;
        printf("DXGI=%04x:%04x LUID=%08lx%08lx flags=%x\n",
               info.VendorId, info.DeviceId, info.AdapterLuid.HighPart, info.AdapterLuid.LowPart, info.Flags);
        if (info.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) continue;
        if (!strcmp(argv[1], "dxgi")) capabilities(adapter.Get());
#ifndef CORE_DXGI_ONLY
        else if (!strcmp(argv[1], "d3d12")) enumerate(wgpu::BackendType::D3D12, &info.AdapterLuid);
#endif
        else return 2;
    }
    return 0;
}
