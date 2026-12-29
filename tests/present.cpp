#include <windows.h>
#include <dxgi1_4.h>
#include <dwmapi.h>
#include <d3d11_1.h>
#include <d3d12.h>
#include <wrl/client.h>
#include <cstdio>
#include "timing.h"
#include "pointer.h"
using Microsoft::WRL::ComPtr;
#define TRY(expr) do { HRESULT status=(expr); if(FAILED(status)){printf("%s failed %08lx\n",#expr,status);return 1;} } while(0)

static unsigned keys, moves;
static LRESULT CALLBACK events(HWND h,UINT m,WPARAM w,LPARAM l) {
    if(m==WM_KEYDOWN) ++keys;
    if(m==WM_INPUT && pointer_changed(l)) ++moves;
    if(m==WM_DESTROY) PostQuitMessage(0);
    return DefWindowProc(h,m,w,l);
}

int main(int argc,char **argv) {
    start_timing();
    setbuf(stdout,nullptr);
    SetErrorMode(SEM_FAILCRITICALERRORS|SEM_NOGPFAULTERRORBOX);
    bool twelve=argc>1 && atoi(argv[1])==12;
    bool full=argc>2;
    WNDCLASS wc={};
    wc.hInstance=GetModuleHandle(nullptr);
    wc.lpszClassName="CoreSwap";
    wc.lpfnWndProc=events;
    RegisterClass(&wc);
    HWND h=CreateWindowEx(WS_EX_TOPMOST,wc.lpszClassName,"Core swap chain",
        WS_VISIBLE|(full?WS_POPUP:WS_OVERLAPPEDWINDOW),full?0:60,full?0:60,
        full?GetSystemMetrics(SM_CXSCREEN):720,full?GetSystemMetrics(SM_CYSCREEN):520,
        nullptr,nullptr,wc.hInstance,nullptr);
    if(!h) return 2;
    if(!watch_pointer(h)) return 2;
    printf("d3d=%d full=%d visible=%d\n",twelve?12:11,full,IsWindowVisible(h));
    ComPtr<IDXGIFactory2> factory;
    TRY(CreateDXGIFactory2(0,IID_PPV_ARGS(&factory)));
    ComPtr<IDXGIAdapter1> adapter;
    DXGI_ADAPTER_DESC1 desc;
    for(UINT i=0;;i++) {
        TRY(factory->EnumAdapters1(i,adapter.ReleaseAndGetAddressOf()));
        TRY(adapter->GetDesc1(&desc));
        if(desc.VendorId==0x1af4 && desc.DeviceId==0x1050 && !(desc.Flags&DXGI_ADAPTER_FLAG_SOFTWARE)) break;
    }
    ComPtr<ID3D11Device> d11;
    ComPtr<ID3D11DeviceContext> immediate;
    ComPtr<ID3D11DeviceContext1> ctx;
    ComPtr<ID3D12Device> d12;
    ComPtr<ID3D12CommandQueue> queue;
    ComPtr<ID3D12Fence> fence;
    ComPtr<ID3D12CommandAllocator> alloc;
    ComPtr<ID3D12GraphicsCommandList> list;
    ComPtr<ID3D12DescriptorHeap> heap;
    if(twelve) {
        TRY(D3D12CreateDevice(adapter.Get(),D3D_FEATURE_LEVEL_11_0,IID_PPV_ARGS(&d12)));
        D3D12_COMMAND_QUEUE_DESC q={};
        TRY(d12->CreateCommandQueue(&q,IID_PPV_ARGS(&queue)));
        TRY(d12->CreateFence(0,D3D12_FENCE_FLAG_NONE,IID_PPV_ARGS(&fence)));
        TRY(d12->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT,IID_PPV_ARGS(&alloc)));
        TRY(d12->CreateCommandList(0,D3D12_COMMAND_LIST_TYPE_DIRECT,alloc.Get(),nullptr,IID_PPV_ARGS(&list)));
        TRY(list->Close());
        D3D12_DESCRIPTOR_HEAP_DESC hd={D3D12_DESCRIPTOR_HEAP_TYPE_RTV,1};
        TRY(d12->CreateDescriptorHeap(&hd,IID_PPV_ARGS(&heap)));
    } else {
        TRY(D3D11CreateDevice(adapter.Get(),D3D_DRIVER_TYPE_UNKNOWN,nullptr,0,nullptr,0,D3D11_SDK_VERSION,&d11,nullptr,&immediate));
        TRY(immediate.As(&ctx));
    }
    DXGI_SWAP_CHAIN_DESC1 sd={};
    sd.Format=DXGI_FORMAT_R8G8B8A8_UNORM;
    sd.SampleDesc.Count=1;
    sd.BufferUsage=DXGI_USAGE_RENDER_TARGET_OUTPUT;
    sd.BufferCount=2;
    sd.SwapEffect=DXGI_SWAP_EFFECT_FLIP_DISCARD;
    ComPtr<IDXGISwapChain1> swap;
    IUnknown *source=twelve?static_cast<IUnknown*>(queue.Get()):static_cast<IUnknown*>(d11.Get());
    TRY(factory->CreateSwapChainForHwnd(source,h,&sd,nullptr,nullptr,&swap));
    ComPtr<IDXGISwapChain3> chain;
    TRY(swap.As(&chain));
    const bool exclusive=full && getenv("CORE_EXCLUSIVE");
    if(exclusive) {
        TRY(chain->SetFullscreenState(TRUE,nullptr));
        TRY(chain->ResizeBuffers(0,0,0,DXGI_FORMAT_UNKNOWN,0));
        puts("exclusive");
    }
    auto timing=reinterpret_cast<decltype(&DwmGetCompositionTimingInfo)>(
        GetProcAddress(LoadLibraryW(L"dwmapi.dll"),"DwmGetCompositionTimingInfo"));
    for(int frame=0;frame<60;frame++) {
        MSG msg;
        while(PeekMessage(&msg,nullptr,0,0,PM_REMOVE)) {
            if(msg.message==WM_QUIT) return 3;
            DispatchMessage(&msg);
        }
        if(frame==30 && !full) {
            SetWindowPos(h,nullptr,0,0,560,400,SWP_NOMOVE|SWP_NOZORDER);
            TRY(chain->ResizeBuffers(0,0,0,DXGI_FORMAT_UNKNOWN,0));
            puts("resized");
        }
        RECT r;
        GetClientRect(h,&r);
        LONG x=(frame*17)%(r.right-100);
        RECT tile={x,40,x+96,r.bottom-40};
        float bg[]={0,0,1,1}, fg[]={1,1,0,1};
        if(frame%10>=5) {bg[0]=1;bg[2]=0;}
        bool verify=frame%5==0;
        UINT pixel=0;
        if(!twelve) {
            ComPtr<ID3D11Texture2D> tex;
            ComPtr<ID3D11RenderTargetView> view;
            TRY(chain->GetBuffer(0,IID_PPV_ARGS(&tex)));
            TRY(d11->CreateRenderTargetView(tex.Get(),nullptr,&view));
            ctx->ClearRenderTargetView(view.Get(),bg);
            ctx->ClearView(view.Get(),fg,&tile,1);
            if(verify) {
                D3D11_TEXTURE2D_DESC t={};
                tex->GetDesc(&t);
                t.Width=t.Height=1;
                t.Usage=D3D11_USAGE_STAGING;
                t.CPUAccessFlags=D3D11_CPU_ACCESS_READ;
                t.MiscFlags=t.BindFlags=0;
                ComPtr<ID3D11Texture2D> staging;
                TRY(d11->CreateTexture2D(&t,nullptr,&staging));
                D3D11_BOX box={0,0,0,1,1,1};
                ctx->CopySubresourceRegion(staging.Get(),0,0,0,0,tex.Get(),0,&box);
                D3D11_MAPPED_SUBRESOURCE map;
                TRY(ctx->Map(staging.Get(),0,D3D11_MAP_READ,0,&map));
                pixel=*static_cast<UINT*>(map.pData);
                ctx->Unmap(staging.Get(),0);
            }
        } else {
            ComPtr<ID3D12Resource> tex;
            TRY(chain->GetBuffer(chain->GetCurrentBackBufferIndex(),IID_PPV_ARGS(&tex)));
            auto view=heap->GetCPUDescriptorHandleForHeapStart();
            d12->CreateRenderTargetView(tex.Get(),nullptr,view);
            TRY(alloc->Reset());
            TRY(list->Reset(alloc.Get(),nullptr));
            D3D12_RESOURCE_BARRIER b={};
            b.Transition={tex.Get(),0,D3D12_RESOURCE_STATE_PRESENT,D3D12_RESOURCE_STATE_RENDER_TARGET};
            list->ResourceBarrier(1,&b);
            list->ClearRenderTargetView(view,bg,0,nullptr);
            list->ClearRenderTargetView(view,fg,1,&tile);
            ComPtr<ID3D12Resource> staging;
            if(verify) {
                D3D12_HEAP_PROPERTIES props={D3D12_HEAP_TYPE_READBACK};
                props.CreationNodeMask=props.VisibleNodeMask=1;
                D3D12_RESOURCE_DESC buffer={D3D12_RESOURCE_DIMENSION_BUFFER,0,256,1,1,1,DXGI_FORMAT_UNKNOWN,{1,0},D3D12_TEXTURE_LAYOUT_ROW_MAJOR};
                TRY(d12->CreateCommittedResource(&props,D3D12_HEAP_FLAG_NONE,&buffer,D3D12_RESOURCE_STATE_COPY_DEST,nullptr,IID_PPV_ARGS(&staging)));
                b.Transition={tex.Get(),0,D3D12_RESOURCE_STATE_RENDER_TARGET,D3D12_RESOURCE_STATE_COPY_SOURCE};
                list->ResourceBarrier(1,&b);
                D3D12_TEXTURE_COPY_LOCATION src={tex.Get(),D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX};
                D3D12_TEXTURE_COPY_LOCATION dst={staging.Get(),D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT};
                dst.PlacedFootprint={0,{sd.Format,1,1,1,256}};
                D3D12_BOX box={0,0,0,1,1,1};
                list->CopyTextureRegion(&dst,0,0,0,&src,&box);
            }
            b.Transition={tex.Get(),0,verify?D3D12_RESOURCE_STATE_COPY_SOURCE:D3D12_RESOURCE_STATE_RENDER_TARGET,D3D12_RESOURCE_STATE_PRESENT};
            list->ResourceBarrier(1,&b);
            TRY(list->Close());
            ID3D12CommandList *commands[]={list.Get()};
            queue->ExecuteCommandLists(1,commands);
            TRY(queue->Signal(fence.Get(),frame+1));
            TRY(fence->SetEventOnCompletion(frame+1,nullptr));
            if(verify) {
                void *ptr;
                TRY(staging->Map(0,nullptr,&ptr));
                pixel=*static_cast<UINT*>(ptr);
                staging->Unmap(0,nullptr);
            }
        }
        if(verify) {
            printf("target=%08x ",pixel);
            if(pixel!=(bg[0]?0xff0000ff:0xffff0000)) {puts("mismatch"); return 5;}
        }
        begin_present();
        HRESULT hr=chain->Present(1,0);
        if(frame%5==0 || hr!=S_OK) printf("frame=%d present=%08lx keys=%u moves=%u\n",frame,hr,keys,moves);
        if(hr!=S_OK) return 4;
        end_present();
        if(verify) {
            DWM_TIMING_INFO t={};
            t.cbSize=sizeof t;
            HRESULT dt=timing?timing(nullptr,&t):E_NOTIMPL;
            DXGI_FRAME_STATISTICS stats={};
            HRESULT st=chain->GetFrameStatistics(&stats);
            POINT pt={12,12};
            ClientToScreen(h,&pt);
            HDC dc=GetDC(nullptr);
            auto color=GetPixel(dc,pt.x,pt.y);
            ReleaseDC(nullptr,dc);
            printf("timing=%08lx composed=%llu displayed=%llu stats=%08lx count=%u screen=%06lx\n",
                dt,t.cFrame,t.cFrameDisplayed,st,stats.PresentCount,color);
        }
        Sleep(80);
    }
    if(exclusive) TRY(chain->SetFullscreenState(FALSE,nullptr));
    chain.Reset();
    swap.Reset();
    DestroyWindow(h);
    puts("closed");
}
