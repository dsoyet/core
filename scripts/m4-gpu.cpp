#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <dxgi1_4.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <d3d12.h>
#include <wrl/client.h>
#include <vulkan/vulkan.h>
#include <cstdio>
#include <vector>
#include <stdexcept>
using Microsoft::WRL::ComPtr;
#define OK(call) do { auto hr_=(call); if(hr_!=0){printf("FAIL line %d code %08x\n",__LINE__,unsigned(hr_));throw std::runtime_error(#call);} }while(0)
static void d11(IDXGIAdapter1 *a) {
    ComPtr<ID3D11Device> d; ComPtr<ID3D11DeviceContext> c;
    D3D_FEATURE_LEVEL fl;
    OK(D3D11CreateDevice(a,D3D_DRIVER_TYPE_UNKNOWN,nullptr,0,nullptr,0,D3D11_SDK_VERSION,&d,&fl,&c));
    D3D11_TEXTURE2D_DESC t={64,64,1,1,DXGI_FORMAT_R8G8B8A8_UNORM,{1,0},D3D11_USAGE_DEFAULT,D3D11_BIND_RENDER_TARGET};
    ComPtr<ID3D11Texture2D> gpu,read;
    OK(d->CreateTexture2D(&t,nullptr,&gpu));
    t.Usage=D3D11_USAGE_STAGING; t.BindFlags=0; t.CPUAccessFlags=D3D11_CPU_ACCESS_READ;
    OK(d->CreateTexture2D(&t,nullptr,&read));
    ComPtr<ID3D11RenderTargetView> view;
    OK(d->CreateRenderTargetView(gpu.Get(),nullptr,&view));
    const float color[]={1,0,1,1};
    c->ClearRenderTargetView(view.Get(),color);
    c->CopyResource(read.Get(),gpu.Get());
    D3D11_MAPPED_SUBRESOURCE map;
    OK(c->Map(read.Get(),0,D3D11_MAP_READ,0,&map));
    for(int y=0;y<64;y++)for(int x=0;x<64;x++)OK(((unsigned*)((char*)map.pData+y*map.RowPitch))[x]^0xffff00ffu);
    c->Unmap(read.Get(),0);
    const char cs[]="RWStructuredBuffer<uint> outbuf:register(u0);"
        "[numthreads(64,1,1)] void main(uint3 id:SV_DispatchThreadID){"
        "uint v=id.x;for(uint i=0;i<32;i++)v=(v*1664525u+1013904223u)^(v>>13);outbuf[id.x]=v;}";
    ComPtr<ID3DBlob> code,errors;
    OK(D3DCompile(cs,strlen(cs),nullptr,nullptr,nullptr,"main","cs_5_0",0,0,&code,&errors));
    ComPtr<ID3D11ComputeShader> shader;
    OK(d->CreateComputeShader(code->GetBufferPointer(),code->GetBufferSize(),nullptr,&shader));
    ComPtr<ID3D11Buffer> result,staging;
    D3D11_BUFFER_DESC bd={16384,D3D11_USAGE_DEFAULT,D3D11_BIND_UNORDERED_ACCESS,0,D3D11_RESOURCE_MISC_BUFFER_STRUCTURED,4};
    OK(d->CreateBuffer(&bd,nullptr,&result));
    bd={16384,D3D11_USAGE_STAGING,0,D3D11_CPU_ACCESS_READ,0,0};
    OK(d->CreateBuffer(&bd,nullptr,&staging));
    ComPtr<ID3D11UnorderedAccessView> uav;
    OK(d->CreateUnorderedAccessView(result.Get(),nullptr,&uav));
    c->CSSetShader(shader.Get(),nullptr,0);
    c->CSSetUnorderedAccessViews(0,1,uav.GetAddressOf(),nullptr);
    c->Dispatch(64,1,1);
    c->CopyResource(staging.Get(),result.Get());
    OK(c->Map(staging.Get(),0,D3D11_MAP_READ,0,&map));
    for(unsigned k=0;k<4096;k++){
        unsigned v=k;
        for(int i=0;i<32;i++)v=(v*1664525u+1013904223u)^(v>>13);
        OK(((unsigned*)map.pData)[k]^v);
    }
    c->Unmap(staging.Get(),0);
    printf("D3D11=PASS FL=%x pixels=4096 compute=4096 ",fl);
}
static void d12(IDXGIAdapter1 *a) {
    ComPtr<ID3D12Device> d;
    OK(D3D12CreateDevice(a,D3D_FEATURE_LEVEL_11_0,IID_PPV_ARGS(&d)));
    D3D_FEATURE_LEVEL levels[]={D3D_FEATURE_LEVEL_12_2,D3D_FEATURE_LEVEL_12_1,D3D_FEATURE_LEVEL_12_0,D3D_FEATURE_LEVEL_11_1,D3D_FEATURE_LEVEL_11_0};
    D3D12_FEATURE_DATA_FEATURE_LEVELS caps={5,levels};
    OK(d->CheckFeatureSupport(D3D12_FEATURE_FEATURE_LEVELS,&caps,sizeof(caps)));
    ComPtr<ID3D12CommandQueue> q; D3D12_COMMAND_QUEUE_DESC desc={};
    OK(d->CreateCommandQueue(&desc,IID_PPV_ARGS(&q)));
    ComPtr<ID3D12CommandAllocator> alloc; ComPtr<ID3D12GraphicsCommandList> cmd;
    OK(d->CreateCommandAllocator(desc.Type,IID_PPV_ARGS(&alloc)));
    OK(d->CreateCommandList(0,desc.Type,alloc.Get(),nullptr,IID_PPV_ARGS(&cmd)));
    D3D12_RESOURCE_DESC tex={D3D12_RESOURCE_DIMENSION_TEXTURE2D,0,64,64,1,1,DXGI_FORMAT_R8G8B8A8_UNORM,{1,0},D3D12_TEXTURE_LAYOUT_UNKNOWN,D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET};
    ComPtr<ID3D12Resource> gpu,read;
    D3D12_HEAP_PROPERTIES heap={D3D12_HEAP_TYPE_DEFAULT};
    OK(d->CreateCommittedResource(&heap,D3D12_HEAP_FLAG_NONE,&tex,D3D12_RESOURCE_STATE_RENDER_TARGET,nullptr,IID_PPV_ARGS(&gpu)));
    D3D12_RESOURCE_DESC buf={D3D12_RESOURCE_DIMENSION_BUFFER,0,16384,1,1,1,DXGI_FORMAT_UNKNOWN,{1,0},D3D12_TEXTURE_LAYOUT_ROW_MAJOR};
    heap.Type=D3D12_HEAP_TYPE_READBACK;
    OK(d->CreateCommittedResource(&heap,D3D12_HEAP_FLAG_NONE,&buf,D3D12_RESOURCE_STATE_COPY_DEST,nullptr,IID_PPV_ARGS(&read)));
    ComPtr<ID3D12DescriptorHeap> rtv;
    D3D12_DESCRIPTOR_HEAP_DESC hd={D3D12_DESCRIPTOR_HEAP_TYPE_RTV,1};
    OK(d->CreateDescriptorHeap(&hd,IID_PPV_ARGS(&rtv)));
    auto h=rtv->GetCPUDescriptorHandleForHeapStart();
    d->CreateRenderTargetView(gpu.Get(),nullptr,h);
    const float green[]={0,1,0,1};
    cmd->ClearRenderTargetView(h,green,0,nullptr);
    D3D12_RESOURCE_BARRIER b={}; b.Transition={gpu.Get(),0,D3D12_RESOURCE_STATE_RENDER_TARGET,D3D12_RESOURCE_STATE_COPY_SOURCE};
    cmd->ResourceBarrier(1,&b);
    D3D12_TEXTURE_COPY_LOCATION src={gpu.Get(),D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX};
    D3D12_TEXTURE_COPY_LOCATION dst={read.Get(),D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT};
    dst.PlacedFootprint.Footprint={tex.Format,64,64,1,256};
    cmd->CopyTextureRegion(&dst,0,0,0,&src,nullptr); OK(cmd->Close());
    ID3D12CommandList* lists[]={cmd.Get()}; q->ExecuteCommandLists(1,lists);
    ComPtr<ID3D12Fence> fence; OK(d->CreateFence(0,D3D12_FENCE_FLAG_NONE,IID_PPV_ARGS(&fence)));
    HANDLE e=CreateEvent(nullptr,FALSE,FALSE,nullptr);
    OK(q->Signal(fence.Get(),1)); OK(fence->SetEventOnCompletion(1,e)); OK(WaitForSingleObject(e,15000)); CloseHandle(e);
    unsigned* p; OK(read->Map(0,nullptr,(void**)&p));
    for(int i=0;i<4096;i++)OK(p[i]^0xff00ff00u);
    read->Unmap(0,nullptr);
    printf("D3D12=PASS FL=%x pixels=4096\n",caps.MaxSupportedFeatureLevel);
}
// Minimal documented D3DKMT structures for the 64-bit Windows ABI.
static void wddm(LUID luid) {
    struct Open { LUID luid; UINT adapter; } o={luid};
    struct Query {UINT adapter,type;void* data;UINT size;};
    HMODULE g=LoadLibraryW(L"gdi32.dll");
    auto open=(LONG(WINAPI*)(Open*))GetProcAddress(g,"D3DKMTOpenAdapterFromLuid");
    auto query=(LONG(WINAPI*)(Query*))GetProcAddress(g,"D3DKMTQueryAdapterInfo");
    auto close=(LONG(WINAPI*)(UINT*))GetProcAddress(g,"D3DKMTCloseAdapter");
    if(!open||!query||!close)throw std::runtime_error("D3DKMT");
    OK(open(&o)); UINT v=0; Query q={o.adapter,13,&v,sizeof(v)};
    LONG status=query(&q);close(&o.adapter);OK(status);
    printf("WDDM=%u.%u ",v/1000,(v%1000)/100);
}
static void vkTest(VkPhysicalDevice p){
    uint32_t n=0; vkGetPhysicalDeviceQueueFamilyProperties(p,&n,nullptr);
    std::vector<VkQueueFamilyProperties> f(n);vkGetPhysicalDeviceQueueFamilyProperties(p,&n,f.data());
    uint32_t i=0;while(i<n&&!(f[i].queueFlags&VK_QUEUE_GRAPHICS_BIT))i++;
    if(i==n)throw std::runtime_error("no graphics queue");
    float priority=1;
    VkDeviceQueueCreateInfo qc={VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,nullptr,0,i,1,&priority};
    VkDeviceCreateInfo dc={VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,nullptr,0,1,&qc};
    VkDevice d; OK(vkCreateDevice(p,&dc,nullptr,&d)); VkQueue queue;vkGetDeviceQueue(d,i,0,&queue);
    VkBufferCreateInfo bc={VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,nullptr,0,16384,VK_BUFFER_USAGE_TRANSFER_DST_BIT};
    VkBuffer b;OK(vkCreateBuffer(d,&bc,nullptr,&b));
    VkMemoryRequirements req;vkGetBufferMemoryRequirements(d,b,&req);
    VkPhysicalDeviceMemoryProperties mem;vkGetPhysicalDeviceMemoryProperties(p,&mem);
    uint32_t j=0;const uint32_t flags=VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT|VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    while(j<mem.memoryTypeCount&&(!(req.memoryTypeBits&(1u<<j))||(mem.memoryTypes[j].propertyFlags&flags)!=flags))j++;
    if(j==mem.memoryTypeCount)throw std::runtime_error("no coherent buffer");
    VkMemoryAllocateInfo ai={VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,nullptr,req.size,j};
    VkDeviceMemory m; OK(vkAllocateMemory(d,&ai,nullptr,&m)); OK(vkBindBufferMemory(d,b,m,0));
    VkCommandPoolCreateInfo pc={VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,nullptr,0,i};
    VkCommandPool pool; OK(vkCreateCommandPool(d,&pc,nullptr,&pool));
    VkCommandBufferAllocateInfo ac={VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,nullptr,pool,VK_COMMAND_BUFFER_LEVEL_PRIMARY,1};
    VkCommandBuffer cmd; OK(vkAllocateCommandBuffers(d,&ac,&cmd));
    VkCommandBufferBeginInfo begin={VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};OK(vkBeginCommandBuffer(cmd,&begin));
    vkCmdFillBuffer(cmd,b,0,16384,0x7142bca9);
    VkMemoryBarrier barrier={VK_STRUCTURE_TYPE_MEMORY_BARRIER,nullptr,VK_ACCESS_TRANSFER_WRITE_BIT,VK_ACCESS_HOST_READ_BIT};
    vkCmdPipelineBarrier(cmd,VK_PIPELINE_STAGE_TRANSFER_BIT,VK_PIPELINE_STAGE_HOST_BIT,0,1,&barrier,0,nullptr,0,nullptr);
    OK(vkEndCommandBuffer(cmd));
    VkSubmitInfo submit={VK_STRUCTURE_TYPE_SUBMIT_INFO,nullptr,0,nullptr,nullptr,1,&cmd};
    OK(vkQueueSubmit(queue,1,&submit,VK_NULL_HANDLE)); OK(vkQueueWaitIdle(queue));
    unsigned* ptr; OK(vkMapMemory(d,m,0,16384,0,(void**)&ptr));
    for(int k=0;k<4096;k++)OK(ptr[k]^0x7142bca9);
    vkUnmapMemory(d,m);vkDestroyCommandPool(d,pool,nullptr);vkDestroyBuffer(d,b,nullptr);
    vkFreeMemory(d,m,nullptr);vkDestroyDevice(d,nullptr);
    printf("Vulkan=PASS bytes=16384\n");
}
int main(int argc,char** argv){
    setbuf(stdout,nullptr);
    unsigned dx=0,vk=0;
    auto target=[](UINT v,UINT id){return (v==0x1002&&id==0x164e)?1u:(v==0x10de&&id==0x28e0)?2u:0u;};
    try{
        ComPtr<IDXGIFactory1> factory; OK(CreateDXGIFactory1(IID_PPV_ARGS(&factory)));
        for(UINT i=0;;i++){
            ComPtr<IDXGIAdapter1> a;
            if(factory->EnumAdapters1(i,&a)==DXGI_ERROR_NOT_FOUND)break;
            DXGI_ADAPTER_DESC1 desc;OK(a->GetDesc1(&desc));
            printf("DXGI %04x:%04x %ls flags=%u ",desc.VendorId,desc.DeviceId,desc.Description,desc.Flags);
            unsigned bit=target(desc.VendorId,desc.DeviceId);
            if(!bit||(desc.Flags&DXGI_ADAPTER_FLAG_SOFTWARE)){puts("SKIP");continue;}
            try{wddm(desc.AdapterLuid);d11(a.Get());d12(a.Get());dx|=bit;}catch(std::exception& e){puts(e.what());}
        }
        VkInstanceCreateInfo ci={VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
        VkInstance inst; OK(vkCreateInstance(&ci,nullptr,&inst));
        uint32_t n=0; OK(vkEnumeratePhysicalDevices(inst,&n,nullptr));
        std::vector<VkPhysicalDevice> devices(n);OK(vkEnumeratePhysicalDevices(inst,&n,devices.data()));
        for(auto p:devices){
            VkPhysicalDeviceProperties info;vkGetPhysicalDeviceProperties(p,&info);
            unsigned bit=target(info.vendorID,info.deviceID);
            if(!bit||(info.deviceType!=VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU&&info.deviceType!=VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU))continue;
            printf("VK %04x:%04x %s API=%u.%u.%u ",info.vendorID,info.deviceID,info.deviceName,VK_VERSION_MAJOR(info.apiVersion),VK_VERSION_MINOR(info.apiVersion),VK_VERSION_PATCH(info.apiVersion));
            try{vkTest(p);vk|=bit;}catch(std::exception& e){puts(e.what());}
        }
        vkDestroyInstance(inst,nullptr);
    }catch(std::exception& e){puts(e.what());return 2;}
    unsigned expected=argc==2&&!strcmp(argv[1],"baseline")?2u:3u;
    return ((dx&vk&expected)==expected)?0:1;
}
