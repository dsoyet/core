// Win32 external-memory round trip on one physical GPU per run.
// The producer owns each NT handle until CreateProcess duplicates it.
// The child closes its copy after importing the object into Vulkan or GL.
// References only (Apache-2.0), no dependency on nvpro_core:
// nvpro-samples/gl_vk_simple_interop f6ba11ff13c38410901c1a7128c42f784c0d067b
// nvpro-samples/gl_vk_async_copy 7bfe239553c3e266c682628477bf4a47dda9ccbe
// OPAQUE_WIN32 requires matching deviceUUID and driverUUID per VkExternalMemoryHandleTypeFlagBits.
#define VK_USE_PLATFORM_WIN32_KHR
#include <vulkan/vulkan.h>
#include <GL/gl.h>
#include <GL/glext.h>
#include <stdio.h>
#include <stdlib.h>
#include "vert.h"
#include "frag.h"

#define NEED(x) do { if (!(x)) { printf("FAIL line %d %s\n",__LINE__,#x); exit(1); } } while (0)
#define VK(x) do { VkResult r=(x); if (r) { printf("FAIL line %d %s VkResult=%d\n",__LINE__,#x,r); exit(1); } } while (0)
#define ST(t) .sType=VK_STRUCTURE_TYPE_##t
#define EXT(f) ((PFN_##f)vkGetDeviceProcAddr(dev,#f))
#define MH VK_EXTERNAL_MEMORY_HANDLE_TYPE_OPAQUE_WIN32_BIT
#define SH VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_OPAQUE_WIN32_BIT
#define FH VK_EXTERNAL_FENCE_HANDLE_TYPE_OPAQUE_WIN32_BIT
#define EXTERNAL VK_QUEUE_FAMILY_EXTERNAL
#define GENERAL VK_IMAGE_LAYOUT_GENERAL
#define NS 5000000000ULL

static VkSubresourceLayout linearLayout;
enum { N=252, BYTES=N*N*4 };
static VkInstance instance;
static VkDevice dev;
static VkPhysicalDevice gpu;
static VkQueue queue;
static unsigned family;
static VkCommandPool pool;
static VkCommandBuffer cmd;
static VkImageSubresourceRange range={VK_IMAGE_ASPECT_COLOR_BIT,0,1,0,1};
static VkImageSubresourceLayers layer={VK_IMAGE_ASPECT_COLOR_BIT,0,0,1};
static VkExtent3D extent={N,N,1};
static const VkFormat rgba=VK_FORMAT_R8G8B8A8_UNORM;
static const unsigned usage=VK_IMAGE_USAGE_TRANSFER_SRC_BIT|VK_IMAGE_USAGE_TRANSFER_DST_BIT|
                            VK_IMAGE_USAGE_SAMPLED_BIT;

static void barrier(VkImage image, VkImageLayout old, VkImageLayout newLayout,
                    unsigned src, unsigned dst, unsigned from, unsigned to) {
    VkImageMemoryBarrier b={ST(IMAGE_MEMORY_BARRIER),.image=image,.subresourceRange=range,
        .oldLayout=old,.newLayout=newLayout,.srcAccessMask=src,.dstAccessMask=dst,
        .srcQueueFamilyIndex=from,.dstQueueFamilyIndex=to};
    vkCmdPipelineBarrier(cmd,VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
                         0,0,NULL,0,NULL,1,&b);
}

static void begin(void) {
    VK(vkResetCommandPool(dev,pool,0));
    VK(vkBeginCommandBuffer(cmd,&(VkCommandBufferBeginInfo){ST(COMMAND_BUFFER_BEGIN_INFO)}));
}

static void submit(VkSemaphore wait, VkSemaphore signal, VkFence fence) {
    VK(vkEndCommandBuffer(cmd));
    VK(vkQueueSubmit(queue,1,&(VkSubmitInfo){ST(SUBMIT_INFO),.commandBufferCount=1,
        .pCommandBuffers=&cmd,.waitSemaphoreCount=!!wait,.pWaitSemaphores=&wait,
        .pWaitDstStageMask=&(VkPipelineStageFlags){VK_PIPELINE_STAGE_ALL_COMMANDS_BIT},
        .signalSemaphoreCount=!!signal,.pSignalSemaphores=&signal},fence));
}

static unsigned memoryType(unsigned mask, unsigned flags) {
    VkPhysicalDeviceMemoryProperties p;
    vkGetPhysicalDeviceMemoryProperties(gpu,&p);
    for (unsigned i=0;i<p.memoryTypeCount;i++) {
        if ((mask&(1u<<i)) && (p.memoryTypes[i].propertyFlags&flags)==flags) return i;
    }
    puts("No matching memory type");
    exit(1);
}

static VkDeviceMemory allocate(VkDeviceSize size,unsigned type,const void *next) {
    VkDeviceMemory mem;
    VK(vkAllocateMemory(dev,&(VkMemoryAllocateInfo){ST(MEMORY_ALLOCATE_INFO),
        .pNext=next,.allocationSize=size,.memoryTypeIndex=type},NULL,&mem));
    return mem;
}

static VkImage makeImage(VkImageTiling tiling,unsigned flags,const void *next) {
    VkImage image;
    VK(vkCreateImage(dev,&(VkImageCreateInfo){ST(IMAGE_CREATE_INFO),.imageType=VK_IMAGE_TYPE_2D,
        .pNext=next,.extent=extent,.format=rgba,.mipLevels=1,.arrayLayers=1,
        .samples=VK_SAMPLE_COUNT_1_BIT,.tiling=tiling,.usage=flags},NULL,&image));
    return image;
}

static VkPipelineShaderStageCreateInfo stage(const uint32_t *code,size_t size,VkShaderStageFlagBits kind) {
    VkShaderModule module;
    VK(vkCreateShaderModule(dev,&(VkShaderModuleCreateInfo){ST(SHADER_MODULE_CREATE_INFO),
        .codeSize=size,.pCode=code},NULL,&module));
    return (VkPipelineShaderStageCreateInfo){ST(PIPELINE_SHADER_STAGE_CREATE_INFO),
        .stage=kind,.module=module,.pName="main"};
}

// Keep the attachment optimal even when the shared image is linear.
static void produce(VkImage shared,VkSemaphore sem,VkFence fence) {
    VkImage color=makeImage(VK_IMAGE_TILING_OPTIMAL,VK_IMAGE_USAGE_TRANSFER_SRC_BIT|
                            VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT,NULL);
    VkMemoryRequirements req;
    vkGetImageMemoryRequirements(dev,color,&req);
    VkDeviceMemory mem=allocate(req.size,memoryType(req.memoryTypeBits,VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT),NULL);
    VK(vkBindImageMemory(dev,color,mem,0));
    VkImageView view;
    VK(vkCreateImageView(dev,&(VkImageViewCreateInfo){ST(IMAGE_VIEW_CREATE_INFO),.image=color,
        .viewType=VK_IMAGE_VIEW_TYPE_2D,.format=rgba,.subresourceRange=range},NULL,&view));
    VkPipelineLayout layout;
    VK(vkCreatePipelineLayout(dev,&(VkPipelineLayoutCreateInfo){ST(PIPELINE_LAYOUT_CREATE_INFO)},NULL,&layout));
    VkRect2D area={{0,0},{N,N}};
    VkPipelineShaderStageCreateInfo shaders[]={stage(vert,sizeof vert,VK_SHADER_STAGE_VERTEX_BIT),
                                               stage(frag,sizeof frag,VK_SHADER_STAGE_FRAGMENT_BIT)};
    VkGraphicsPipelineCreateInfo ci={ST(GRAPHICS_PIPELINE_CREATE_INFO),.layout=layout,.stageCount=2,
        .pStages=shaders,.pNext=&(VkPipelineRenderingCreateInfo){ST(PIPELINE_RENDERING_CREATE_INFO),
            .colorAttachmentCount=1,.pColorAttachmentFormats=&rgba},
        .pVertexInputState=&(VkPipelineVertexInputStateCreateInfo){ST(PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO)},
        .pInputAssemblyState=&(VkPipelineInputAssemblyStateCreateInfo){ST(PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO),
            .topology=VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST},
        .pViewportState=&(VkPipelineViewportStateCreateInfo){ST(PIPELINE_VIEWPORT_STATE_CREATE_INFO),
            .viewportCount=1,.pViewports=&(VkViewport){0,0,N,N,0,1},.scissorCount=1,.pScissors=&area},
        .pRasterizationState=&(VkPipelineRasterizationStateCreateInfo){ST(PIPELINE_RASTERIZATION_STATE_CREATE_INFO),
            .lineWidth=1},
        .pMultisampleState=&(VkPipelineMultisampleStateCreateInfo){ST(PIPELINE_MULTISAMPLE_STATE_CREATE_INFO),
            .rasterizationSamples=VK_SAMPLE_COUNT_1_BIT},
        .pColorBlendState=&(VkPipelineColorBlendStateCreateInfo){ST(PIPELINE_COLOR_BLEND_STATE_CREATE_INFO),
            .attachmentCount=1,.pAttachments=&(VkPipelineColorBlendAttachmentState){.colorWriteMask=15}}};
    VkPipeline pipe;
    VK(vkCreateGraphicsPipelines(dev,NULL,1,&ci,NULL,&pipe));
    begin();
    barrier(color,0,VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,0,VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,family,family);
    vkCmdBeginRendering(cmd,&(VkRenderingInfo){ST(RENDERING_INFO),.renderArea=area,.layerCount=1,
        .colorAttachmentCount=1,.pColorAttachments=&(VkRenderingAttachmentInfo){ST(RENDERING_ATTACHMENT_INFO),
            .imageView=view,.imageLayout=VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .loadOp=VK_ATTACHMENT_LOAD_OP_CLEAR,.storeOp=VK_ATTACHMENT_STORE_OP_STORE,
            .clearValue.color.float32={0,0,1,1}}});
    vkCmdBindPipeline(cmd,VK_PIPELINE_BIND_POINT_GRAPHICS,pipe);
    vkCmdDraw(cmd,3,1,0,0);
    vkCmdEndRendering(cmd);
    barrier(color,VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,GENERAL,VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
            VK_ACCESS_TRANSFER_READ_BIT,family,family);
    barrier(shared,0,GENERAL,0,VK_ACCESS_TRANSFER_WRITE_BIT,family,family);
    vkCmdCopyImage(cmd,color,GENERAL,shared,GENERAL,1,&(VkImageCopy){
        .srcSubresource=layer,.dstSubresource=layer,.extent=extent});
    barrier(shared,GENERAL,GENERAL,VK_ACCESS_TRANSFER_WRITE_BIT,0,family,EXTERNAL);
    submit(NULL,sem,fence);
    VK(vkWaitForFences(dev,1,&fence,VK_TRUE,NS));
    vkDestroyPipeline(dev,pipe,NULL);
    for (int i=0;i<2;i++) vkDestroyShaderModule(dev,shaders[i].module,NULL);
    vkDestroyPipelineLayout(dev,layout,NULL);
    vkDestroyImageView(dev,view,NULL);
    vkDestroyImage(dev,color,NULL);
    vkFreeMemory(dev,mem,NULL);
}

static void pixels(const uint32_t *data) {
    printf("readback center=%08x corner=%08x\n",data[(N+1)*N/2],data[0]);
    NEED(data[(N+1)*N/2]==0xff0000ff && data[0]==0xffff0000);
}

static HWND window(void) {
    WNDCLASSA wc={.style=CS_OWNDC,.lpfnWndProc=DefWindowProcA,
                  .hInstance=GetModuleHandle(NULL),.lpszClassName="CoreInterop"};
    NEED(RegisterClassA(&wc));
    HWND hwnd=CreateWindowExA(WS_EX_TOPMOST|WS_EX_NOACTIVATE,wc.lpszClassName,"Core interop",
        WS_POPUP|WS_VISIBLE,80,80,N,N,NULL,NULL,wc.hInstance,NULL);
    NEED(hwnd);
    return hwnd;
}

// A vertical flip moves the triangle edge over two physical desktop samples.
static void sample(HWND hwnd,int flip) {
    MSG m;
    while (PeekMessage(&m,NULL,0,0,PM_REMOVE)) DispatchMessage(&m);
    Sleep(120);
    POINT a={N/4,N/4}, b={N/4,3*N/4};
    NEED(ClientToScreen(hwnd,&a) && ClientToScreen(hwnd,&b));
    NEED(WindowFromPoint(a)==hwnd && WindowFromPoint(b)==hwnd);
    HDC dc=GetDC(NULL);
    NEED(dc);
    COLORREF top=GetPixel(dc,a.x,a.y),bottom=GetPixel(dc,b.x,b.y);
    ReleaseDC(NULL,dc);
    printf("HWND flip=%d top=%06lx bottom=%06lx\n",flip,top,bottom);
    NEED(top==(flip?0xff0000:0xff) && bottom==(flip?0xff:0xff0000));
}

static void display(VkImage image,VkImageTiling tiling) {
    HWND hwnd=window();
    VkSurfaceKHR surface;
    VK(vkCreateWin32SurfaceKHR(instance,&(VkWin32SurfaceCreateInfoKHR){
        ST(WIN32_SURFACE_CREATE_INFO_KHR),.hwnd=hwnd,.hinstance=GetModuleHandle(NULL)},NULL,&surface));
    VkBool32 supported;
    VK(vkGetPhysicalDeviceSurfaceSupportKHR(gpu,family,surface,&supported));
    NEED(supported);
    VkSurfaceCapabilitiesKHR caps;
    VK(vkGetPhysicalDeviceSurfaceCapabilitiesKHR(gpu,surface,&caps));
    NEED(caps.supportedUsageFlags&VK_IMAGE_USAGE_TRANSFER_DST_BIT);
    NEED(caps.currentExtent.width==N && caps.currentExtent.height==N);
    VkFormatProperties p;
    vkGetPhysicalDeviceFormatProperties(gpu,rgba,&p);
    NEED((tiling?p.linearTilingFeatures:p.optimalTilingFeatures)&VK_FORMAT_FEATURE_BLIT_SRC_BIT);
    unsigned count=0;
    VK(vkGetPhysicalDeviceSurfaceFormatsKHR(gpu,surface,&count,NULL));
    NEED(count);
    VkSurfaceFormatKHR formats[count];
    VK(vkGetPhysicalDeviceSurfaceFormatsKHR(gpu,surface,&count,formats));
    unsigned i=0;
    while (i<count && formats[i].format!=VK_FORMAT_B8G8R8A8_UNORM) i++;
    NEED(i<count);
    vkGetPhysicalDeviceFormatProperties(gpu,formats[i].format,&p);
    NEED(p.optimalTilingFeatures&VK_FORMAT_FEATURE_BLIT_DST_BIT);
    VkSwapchainKHR swap;
    VK(vkCreateSwapchainKHR(dev,&(VkSwapchainCreateInfoKHR){ST(SWAPCHAIN_CREATE_INFO_KHR),
        .surface=surface,.minImageCount=caps.minImageCount,.imageFormat=formats[i].format,
        .imageColorSpace=formats[i].colorSpace,.imageExtent={N,N},.imageArrayLayers=1,
        .imageUsage=VK_IMAGE_USAGE_TRANSFER_DST_BIT,.preTransform=caps.currentTransform,
        .compositeAlpha=VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR,.presentMode=VK_PRESENT_MODE_FIFO_KHR},NULL,&swap));
    VK(vkGetSwapchainImagesKHR(dev,swap,&count,NULL));
    VkImage images[count];
    VK(vkGetSwapchainImagesKHR(dev,swap,&count,images));
    VkFence ready;
    VK(vkCreateFence(dev,&(VkFenceCreateInfo){ST(FENCE_CREATE_INFO)},NULL,&ready));
    for (int frame=0;frame<4;frame++) {
        int flip=frame%2;
        unsigned index;
        VK(vkAcquireNextImageKHR(dev,swap,NS,NULL,ready,&index));
        VK(vkWaitForFences(dev,1,&ready,VK_TRUE,NS));
        VK(vkResetFences(dev,1,&ready));
        begin();
        barrier(images[index],0,GENERAL,0,VK_ACCESS_TRANSFER_WRITE_BIT,family,family);
        vkCmdBlitImage(cmd,image,GENERAL,images[index],GENERAL,1,&(VkImageBlit){
            .srcSubresource=layer,.dstSubresource=layer,.srcOffsets={{0,flip?N:0,0},{N,flip?0:N,1}},
            .dstOffsets[1]={N,N,1}},VK_FILTER_NEAREST);
        barrier(images[index],GENERAL,VK_IMAGE_LAYOUT_PRESENT_SRC_KHR,VK_ACCESS_TRANSFER_WRITE_BIT,0,
                family,family);
        submit(NULL,NULL,NULL);
        VK(vkQueuePresentKHR(queue,&(VkPresentInfoKHR){ST(PRESENT_INFO_KHR),
            .swapchainCount=1,.pSwapchains=&swap,.pImageIndices=&index}));
        VK(vkQueueWaitIdle(queue));
        sample(hwnd,flip);
    }
    vkDestroyFence(dev,ready,NULL);
    vkDestroySwapchainKHR(dev,swap,NULL);
    vkDestroySurfaceKHR(instance,surface,NULL);
    DestroyWindow(hwnd);
}

static void consume(VkImage image,VkImageTiling tiling,VkSemaphore sem) {
    VkBuffer buf;
    VK(vkCreateBuffer(dev,&(VkBufferCreateInfo){ST(BUFFER_CREATE_INFO),.size=BYTES,
        .usage=VK_BUFFER_USAGE_TRANSFER_DST_BIT},NULL,&buf));
    VkMemoryRequirements req;
    vkGetBufferMemoryRequirements(dev,buf,&req);
    VkDeviceMemory mem=allocate(req.size,memoryType(req.memoryTypeBits,
        VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT|VK_MEMORY_PROPERTY_HOST_COHERENT_BIT),NULL);
    VK(vkBindBufferMemory(dev,buf,mem,0));
    begin();
    barrier(image,GENERAL,GENERAL,0,VK_ACCESS_TRANSFER_READ_BIT,EXTERNAL,family);
    vkCmdCopyImageToBuffer(cmd,image,GENERAL,buf,1,&(VkBufferImageCopy){
        .imageSubresource=layer,.imageExtent=extent});
    vkCmdPipelineBarrier(cmd,VK_PIPELINE_STAGE_TRANSFER_BIT,VK_PIPELINE_STAGE_HOST_BIT,0,1,
        &(VkMemoryBarrier){ST(MEMORY_BARRIER),.srcAccessMask=VK_ACCESS_TRANSFER_WRITE_BIT,
            .dstAccessMask=VK_ACCESS_HOST_READ_BIT},0,NULL,0,NULL);
    submit(sem,NULL,NULL);
    VK(vkQueueWaitIdle(queue));
    void *data;
    VK(vkMapMemory(dev,mem,0,BYTES,0,&data));
    pixels(data);
    vkUnmapMemory(dev,mem);
    vkDestroyBuffer(dev,buf,NULL);
    vkFreeMemory(dev,mem,NULL);
    display(image,tiling);
}

#define GL(name,type) PFNGL##type##PROC name=(PFNGL##type##PROC)wglGetProcAddress(#name); NEED(name)
#define GL_OK() do { GLenum e=glGetError(); if (e) { printf("GL error=%04x\n",e); NEED(!e); } } while (0)

static int glRead(HANDLE *handles,VkDeviceSize size,VkImageTiling tiling,VkPhysicalDeviceIDProperties *id,int pbo) {
    HWND hwnd=window();
    HDC dc=GetDC(hwnd);
    PIXELFORMATDESCRIPTOR desc={.nSize=sizeof desc,.nVersion=1,
        .dwFlags=PFD_DRAW_TO_WINDOW|PFD_SUPPORT_OPENGL|PFD_DOUBLEBUFFER,
        .iPixelType=PFD_TYPE_RGBA,.cColorBits=32};
    NEED(SetPixelFormat(dc,ChoosePixelFormat(dc,&desc),&desc));
    HGLRC ctx=wglCreateContext(dc);
    NEED(ctx && wglMakeCurrent(dc,ctx));
    const char *extensions=(const char *)glGetString(GL_EXTENSIONS);
    printf("GL renderer=%s\n",glGetString(GL_RENDERER));
    int result=2;
    if (!extensions || !strstr(extensions,"GL_EXT_memory_object_win32") ||
        !strstr(extensions,"GL_EXT_semaphore_win32")) {
        puts("SKIP no Win32 GL interop extensions");
        goto done;
    }
    GL(glGetUnsignedBytevEXT,GETUNSIGNEDBYTEVEXT);
    GL(glGetUnsignedBytei_vEXT,GETUNSIGNEDBYTEI_VEXT);
    GLubyte uuid[16],driver[16];
    glGetUnsignedBytei_vEXT(GL_DEVICE_UUID_EXT,0,uuid);
    glGetUnsignedBytevEXT(GL_DRIVER_UUID_EXT,driver);
    GL_OK();
    if (memcmp(uuid,id->deviceUUID,16) || memcmp(driver,id->driverUUID,16)) {
        puts("SKIP GL device or driver UUID mismatch");
        goto done;
    }
    GL(glGetInternalformativ,GETINTERNALFORMATIV);
    GLint count,types[16];
    glGetInternalformativ(GL_TEXTURE_2D,GL_RGBA8,GL_NUM_TILING_TYPES_EXT,1,&count);
    GL_OK();
    NEED(count>=0 && count<=16);
    glGetInternalformativ(GL_TEXTURE_2D,GL_RGBA8,GL_TILING_TYPES_EXT,count,types);
    GL_OK();
    int supported=0;
    GLint target=tiling?GL_LINEAR_TILING_EXT:GL_OPTIMAL_TILING_EXT;
    for (int i=0;i<count;i++) {
        printf("GL tiling=%04x\n",types[i]);
        if (types[i]==target) supported=1;
    }
    if (!supported && !pbo) {
        puts("SKIP unsupported GL tiling");
        goto done;
    }
    GL(glCreateMemoryObjectsEXT,CREATEMEMORYOBJECTSEXT);
    GL(glMemoryObjectParameterivEXT,MEMORYOBJECTPARAMETERIVEXT);
    GL(glImportMemoryWin32HandleEXT,IMPORTMEMORYWIN32HANDLEEXT);
    GL(glGenSemaphoresEXT,GENSEMAPHORESEXT);
    GL(glImportSemaphoreWin32HandleEXT,IMPORTSEMAPHOREWIN32HANDLEEXT);
    GL(glTexStorageMem2DEXT,TEXSTORAGEMEM2DEXT);
    GL(glWaitSemaphoreEXT,WAITSEMAPHOREEXT);
    GL(glDeleteSemaphoresEXT,DELETESEMAPHORESEXT);
    GL(glDeleteMemoryObjectsEXT,DELETEMEMORYOBJECTSEXT);
    GLuint mem,texture,sem;
    glCreateMemoryObjectsEXT(1,&mem);
    if (!pbo) glMemoryObjectParameterivEXT(mem,GL_DEDICATED_MEMORY_OBJECT_EXT,&(GLint){GL_TRUE});
    glImportMemoryWin32HandleEXT(mem,size,GL_HANDLE_TYPE_OPAQUE_WIN32_EXT,handles[0]);
    GL_OK();
    glGenSemaphoresEXT(1,&sem);
    glImportSemaphoreWin32HandleEXT(sem,GL_HANDLE_TYPE_OPAQUE_WIN32_EXT,handles[1]);
    GL_OK();
    glGenTextures(1,&texture);
    glBindTexture(GL_TEXTURE_2D,texture);
    if (pbo) {
        GL(glCreateBuffers,CREATEBUFFERS);
        GL(glNamedBufferStorageMemEXT,NAMEDBUFFERSTORAGEMEMEXT);
        GL(glBindBuffer,BINDBUFFER);
        GL(glDeleteBuffers,DELETEBUFFERS);
        GLuint buffer;
        glCreateBuffers(1,&buffer);
        glNamedBufferStorageMemEXT(buffer,size,mem,0);
        GL_OK();
        glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA8,N,N,0,GL_RGBA,GL_UNSIGNED_BYTE,NULL);
        glWaitSemaphoreEXT(sem,1,&buffer,0,NULL,NULL);
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER,buffer);
        NEED(linearLayout.rowPitch%4==0);
        glPixelStorei(GL_UNPACK_ROW_LENGTH,linearLayout.rowPitch/4);
        glTexSubImage2D(GL_TEXTURE_2D,0,0,0,N,N,GL_RGBA,GL_UNSIGNED_BYTE,(void *)linearLayout.offset);
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER,0);
        glDeleteBuffers(1,&buffer);
        GL_OK();
    } else {
        glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_TILING_EXT,target);
        GL_OK();
        glTexStorageMem2DEXT(GL_TEXTURE_2D,1,GL_RGBA8,N,N,mem,0);
        GL_OK();
        glWaitSemaphoreEXT(sem,0,NULL,1,&texture,&(GLenum){GL_LAYOUT_GENERAL_EXT});
    }
    uint32_t *data=malloc(BYTES);
    NEED(data);
    glGetTexImage(GL_TEXTURE_2D,0,GL_RGBA,GL_UNSIGNED_BYTE,data);
    GL_OK();
    pixels(data);
    free(data);
    glDeleteTextures(1,&texture);
    glDeleteSemaphoresEXT(1,&sem);
    glDeleteMemoryObjectsEXT(1,&mem);
    GL_OK();
    result=0;
done:
    NEED(wglMakeCurrent(NULL,NULL));
    NEED(wglDeleteContext(ctx));
    ReleaseDC(hwnd,dc);
    DestroyWindow(hwnd);
    NEED(CloseHandle(handles[0]) && CloseHandle(handles[1]));
    return result;
}

// Restrict inheritance to exported handles and a copy of our test log.
static int child(HANDLE *h,unsigned vendor,int linear,int gl,const char *id,unsigned type,VkDeviceSize size) {
    STARTUPINFOEXA si={.StartupInfo.cb=sizeof si};
    PROCESS_INFORMATION pi;
    char exe[MAX_PATH],args[1024];
    NEED(GetModuleFileNameA(NULL,exe,sizeof exe)<sizeof exe);
    HANDLE self=GetCurrentProcess();
    unsigned n=gl?2:3;
    for (unsigned i=0;i<n;i++) NEED(SetHandleInformation(h[i],HANDLE_FLAG_INHERIT,HANDLE_FLAG_INHERIT));
    HANDLE list[]={h[0],h[1],h[2],NULL};
    NEED(DuplicateHandle(self,GetStdHandle(STD_OUTPUT_HANDLE),self,&list[n],0,TRUE,DUPLICATE_SAME_ACCESS));
    si.StartupInfo.dwFlags=STARTF_USESTDHANDLES;
    si.StartupInfo.hStdOutput=si.StartupInfo.hStdError=list[n];
    SIZE_T bytes=0;
    InitializeProcThreadAttributeList(NULL,1,0,&bytes);
    si.lpAttributeList=malloc(bytes);
    NEED(si.lpAttributeList && InitializeProcThreadAttributeList(si.lpAttributeList,1,0,&bytes));
    NEED(UpdateProcThreadAttribute(si.lpAttributeList,0,PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
        list,(n+1)*sizeof(HANDLE),NULL,NULL));
    snprintf(args,sizeof args,"interop %x %d %d %s %u %llu %llu %llu %llu %llu %llu",vendor,linear,gl,id,
        type,size,(uintptr_t)h[0],(uintptr_t)h[1],gl?0:(uintptr_t)h[2],linearLayout.offset,linearLayout.rowPitch);
    NEED(CreateProcessA(exe,args,NULL,NULL,TRUE,EXTENDED_STARTUPINFO_PRESENT,NULL,NULL,&si.StartupInfo,&pi));
    DeleteProcThreadAttributeList(si.lpAttributeList);
    free(si.lpAttributeList);
    NEED(CloseHandle(pi.hThread));
    for (unsigned i=0;i<=n;i++) NEED(CloseHandle(list[i]));
    DWORD exitCode;
    if (WaitForSingleObject(pi.hProcess,20000)!=WAIT_OBJECT_0) {
        puts("FAIL child timeout");
        NEED(TerminateProcess(pi.hProcess,1));
        NEED(WaitForSingleObject(pi.hProcess,5000)==WAIT_OBJECT_0);
    }
    NEED(GetExitCodeProcess(pi.hProcess,&exitCode));
    NEED(CloseHandle(pi.hProcess));
    return exitCode;
}

static int checkSupport(VkImageTiling tiling) {
    VkExternalImageFormatProperties ext={ST(EXTERNAL_IMAGE_FORMAT_PROPERTIES)};
    VkImageFormatProperties2 format={ST(IMAGE_FORMAT_PROPERTIES_2),.pNext=&ext};
    VkResult status=vkGetPhysicalDeviceImageFormatProperties2(gpu,&(VkPhysicalDeviceImageFormatInfo2){
        ST(PHYSICAL_DEVICE_IMAGE_FORMAT_INFO_2),.format=rgba,.type=VK_IMAGE_TYPE_2D,.tiling=tiling,
        .usage=usage,.pNext=&(VkPhysicalDeviceExternalImageFormatInfo){
            ST(PHYSICAL_DEVICE_EXTERNAL_IMAGE_FORMAT_INFO),.handleType=MH}},&format);
    VkExternalSemaphoreProperties sem={ST(EXTERNAL_SEMAPHORE_PROPERTIES)};
    vkGetPhysicalDeviceExternalSemaphoreProperties(gpu,&(VkPhysicalDeviceExternalSemaphoreInfo){
        ST(PHYSICAL_DEVICE_EXTERNAL_SEMAPHORE_INFO),.handleType=SH},&sem);
    VkExternalFenceProperties fence={ST(EXTERNAL_FENCE_PROPERTIES)};
    vkGetPhysicalDeviceExternalFenceProperties(gpu,&(VkPhysicalDeviceExternalFenceInfo){
        ST(PHYSICAL_DEVICE_EXTERNAL_FENCE_INFO),.handleType=FH},&fence);
    unsigned features=ext.externalMemoryProperties.externalMemoryFeatures;
    printf("RGBA8 tiling=%s formatResult=%d external memory=%x semaphore=%x fence=%x\n",
        tiling?"linear":"optimal",status,features,sem.externalSemaphoreFeatures,fence.externalFenceFeatures);
    if (status!=VK_SUCCESS && status!=VK_ERROR_FORMAT_NOT_SUPPORTED) VK(status);
    return status==VK_SUCCESS && (features&VK_EXTERNAL_MEMORY_FEATURE_EXPORTABLE_BIT) &&
           (features&VK_EXTERNAL_MEMORY_FEATURE_IMPORTABLE_BIT) &&
           (sem.externalSemaphoreFeatures&VK_EXTERNAL_SEMAPHORE_FEATURE_IMPORTABLE_BIT) &&
           (sem.externalSemaphoreFeatures&VK_EXTERNAL_SEMAPHORE_FEATURE_EXPORTABLE_BIT) &&
           (fence.externalFenceFeatures&VK_EXTERNAL_FENCE_FEATURE_IMPORTABLE_BIT) &&
           (fence.externalFenceFeatures&VK_EXTERNAL_FENCE_FEATURE_EXPORTABLE_BIT);
}

static void setup(void) {
    unsigned n=0;
    vkGetPhysicalDeviceQueueFamilyProperties(gpu,&n,NULL);
    VkQueueFamilyProperties families[n];
    vkGetPhysicalDeviceQueueFamilyProperties(gpu,&n,families);
    while (family<n && !(families[family].queueFlags&VK_QUEUE_GRAPHICS_BIT)) family++;
    NEED(family<n);
    VK(vkCreateDevice(gpu,&(VkDeviceCreateInfo){ST(DEVICE_CREATE_INFO),
        .pNext=&(VkPhysicalDeviceDynamicRenderingFeatures){ST(PHYSICAL_DEVICE_DYNAMIC_RENDERING_FEATURES),
            .dynamicRendering=VK_TRUE},
        .queueCreateInfoCount=1,.pQueueCreateInfos=&(VkDeviceQueueCreateInfo){ST(DEVICE_QUEUE_CREATE_INFO),
            .queueFamilyIndex=family,.queueCount=1,.pQueuePriorities=&(float){1}},
        .enabledExtensionCount=4,.ppEnabledExtensionNames=(const char*[]){
            VK_KHR_EXTERNAL_MEMORY_WIN32_EXTENSION_NAME,VK_KHR_EXTERNAL_FENCE_WIN32_EXTENSION_NAME,
            VK_KHR_EXTERNAL_SEMAPHORE_WIN32_EXTENSION_NAME,VK_KHR_SWAPCHAIN_EXTENSION_NAME}},NULL,&dev));
    vkGetDeviceQueue(dev,family,0,&queue);
    VK(vkCreateCommandPool(dev,&(VkCommandPoolCreateInfo){ST(COMMAND_POOL_CREATE_INFO),
        .queueFamilyIndex=family},NULL,&pool));
    VK(vkAllocateCommandBuffers(dev,&(VkCommandBufferAllocateInfo){ST(COMMAND_BUFFER_ALLOCATE_INFO),
        .commandPool=pool,.commandBufferCount=1},&cmd));
}

static int run(int argc,char **argv) {
    NEED(argc==4 || argc==12);
    int importer=argc==12;
    unsigned vendor=strtoul(argv[1],NULL,16);
    VkImageTiling tiling=atoi(argv[2]);
    int gl=atoi(argv[3]);
    unsigned n=0;
    VK(vkEnumeratePhysicalDevices(instance,&n,NULL));
    NEED(n);
    VkPhysicalDevice devices[n];
    VK(vkEnumeratePhysicalDevices(instance,&n,devices));
    char key[65];
    VkPhysicalDeviceIDProperties id={ST(PHYSICAL_DEVICE_ID_PROPERTIES)};
    VkPhysicalDeviceProperties2 p={ST(PHYSICAL_DEVICE_PROPERTIES_2),.pNext=&id};
    for (unsigned i=0;i<n;i++) {
        vkGetPhysicalDeviceProperties2(devices[i],&p);
        if (p.properties.vendorID!=vendor ||
            (p.properties.deviceType!=VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU &&
             p.properties.deviceType!=VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU)) continue;
        for (int j=0;j<16;j++) sprintf(key+2*j,"%02x",id.deviceUUID[j]);
        for (int j=0;j<16;j++) sprintf(key+32+2*j,"%02x",id.driverUUID[j]);
        if (importer && strcmp(key,argv[4])) continue;
        gpu=devices[i];
        break;
    }
    NEED(gpu && p.properties.apiVersion>=VK_API_VERSION_1_3);
    printf("%s pid=%lu %s driver=%08x device+driverUUID=%s\n",importer?"import":"export",
        GetCurrentProcessId(),p.properties.deviceName,p.properties.driverVersion,key);
    HANDLE h[3]={0};
    if (importer) {
        for (int i=0;i<3;i++) h[i]=(HANDLE)(uintptr_t)strtoull(argv[i+7],NULL,10);
        linearLayout.offset=strtoull(argv[10],NULL,10);
        linearLayout.rowPitch=strtoull(argv[11],NULL,10);
        if (gl) return glRead(h,strtoull(argv[6],NULL,10),tiling,&id,gl==2);
    }
    if (!checkSupport(tiling)) return 2;
    setup();
    VkImage image=makeImage(tiling,usage,&(VkExternalMemoryImageCreateInfo){
        ST(EXTERNAL_MEMORY_IMAGE_CREATE_INFO),.handleTypes=MH});
    VkMemoryDedicatedRequirements need={ST(MEMORY_DEDICATED_REQUIREMENTS)};
    VkMemoryRequirements2 req2={ST(MEMORY_REQUIREMENTS_2),.pNext=&need};
    vkGetImageMemoryRequirements2(dev,&(VkImageMemoryRequirementsInfo2){
        ST(IMAGE_MEMORY_REQUIREMENTS_INFO_2),.image=image},&req2);
    VkMemoryRequirements req=req2.memoryRequirements;
    unsigned type=memoryType(req.memoryTypeBits,VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
    if (gl==2 && (tiling!=VK_IMAGE_TILING_LINEAR || need.requiresDedicatedAllocation)) {
        puts("SKIP PBO alias requires non-dedicated linear memory");
        vkDestroyImage(dev,image,NULL);
        vkDestroyCommandPool(dev,pool,NULL);
        vkDestroyDevice(dev,NULL);
        return 2;
    }
    printf("size=%llu mask=%x memoryType=%u alignment=%llu bindOffset=0 dedicated=%d required=%u preferred=%u\n",
        req.size,req.memoryTypeBits,type,req.alignment,gl!=2,need.requiresDedicatedAllocation,
        need.prefersDedicatedAllocation);
    if (tiling==VK_IMAGE_TILING_LINEAR) {
        VkSubresourceLayout l;
        vkGetImageSubresourceLayout(dev,image,&(VkImageSubresource){.aspectMask=VK_IMAGE_ASPECT_COLOR_BIT},&l);
        linearLayout=l;
        printf("offset=%llu rowPitch=%llu\n",l.offset,l.rowPitch);
        NEED(l.rowPitch>=N*4 && l.offset+l.rowPitch*(N-1)+N*4<=req.size);
    }
    VkExportMemoryAllocateInfo exp={ST(EXPORT_MEMORY_ALLOCATE_INFO),.handleTypes=MH};
    VkImportMemoryWin32HandleInfoKHR imp={ST(IMPORT_MEMORY_WIN32_HANDLE_INFO_KHR),
        .handleType=MH,.handle=h[0]};
    if (importer) NEED(type==strtoul(argv[5],NULL,10) && req.size==strtoull(argv[6],NULL,10));
    VkDeviceMemory mem=allocate(req.size,type,gl==2?(void *)&exp:&(VkMemoryDedicatedAllocateInfo){
        ST(MEMORY_DEDICATED_ALLOCATE_INFO),.image=image,.pNext=importer?(void *)&imp:(void *)&exp});
    VK(vkBindImageMemory(dev,image,mem,0));
    VkSemaphore sem;
    VkFence fence;
    VK(vkCreateSemaphore(dev,&(VkSemaphoreCreateInfo){ST(SEMAPHORE_CREATE_INFO),
        .pNext=importer?NULL:&(VkExportSemaphoreCreateInfo){
            ST(EXPORT_SEMAPHORE_CREATE_INFO),.handleTypes=SH}},NULL,&sem));
    VK(vkCreateFence(dev,&(VkFenceCreateInfo){ST(FENCE_CREATE_INFO),
        .pNext=importer?NULL:&(VkExportFenceCreateInfo){
            ST(EXPORT_FENCE_CREATE_INFO),.handleTypes=FH}},NULL,&fence));
    int rc=0;
    if (importer) {
        VK(EXT(vkImportSemaphoreWin32HandleKHR)(dev,&(VkImportSemaphoreWin32HandleInfoKHR){
            ST(IMPORT_SEMAPHORE_WIN32_HANDLE_INFO_KHR),.semaphore=sem,.handleType=SH,.handle=h[1]}));
        VK(EXT(vkImportFenceWin32HandleKHR)(dev,&(VkImportFenceWin32HandleInfoKHR){
            ST(IMPORT_FENCE_WIN32_HANDLE_INFO_KHR),.fence=fence,.handleType=FH,.handle=h[2]}));
        for (int i=0;i<3;i++) NEED(CloseHandle(h[i]));
        VK(vkWaitForFences(dev,1,&fence,VK_TRUE,NS));
        consume(image,tiling,sem);
    } else {
        VK(EXT(vkGetMemoryWin32HandleKHR)(dev,&(VkMemoryGetWin32HandleInfoKHR){
            ST(MEMORY_GET_WIN32_HANDLE_INFO_KHR),.handleType=MH,.memory=mem},h));
        VK(EXT(vkGetSemaphoreWin32HandleKHR)(dev,&(VkSemaphoreGetWin32HandleInfoKHR){
            ST(SEMAPHORE_GET_WIN32_HANDLE_INFO_KHR),.handleType=SH,.semaphore=sem},h+1));
        if (!gl) VK(EXT(vkGetFenceWin32HandleKHR)(dev,&(VkFenceGetWin32HandleInfoKHR){
            ST(FENCE_GET_WIN32_HANDLE_INFO_KHR),.handleType=FH,.fence=fence},h+2));
        produce(image,sem,fence);
        rc=child(h,vendor,tiling,gl,key,type,req.size);
    }
    vkDestroyCommandPool(dev,pool,NULL);
    vkDestroyFence(dev,fence,NULL);
    vkDestroySemaphore(dev,sem,NULL);
    vkDestroyImage(dev,image,NULL);
    vkFreeMemory(dev,mem,NULL);
    vkDestroyDevice(dev,NULL);
    return rc;
}

int main(int argc,char **argv) {
    setbuf(stdout,NULL);
    SetProcessDPIAware();
    VK(vkCreateInstance(&(VkInstanceCreateInfo){ST(INSTANCE_CREATE_INFO),.enabledExtensionCount=2,
        .ppEnabledExtensionNames=(const char*[]){VK_KHR_SURFACE_EXTENSION_NAME,VK_KHR_WIN32_SURFACE_EXTENSION_NAME},
        .pApplicationInfo=&(VkApplicationInfo){ST(APPLICATION_INFO),.apiVersion=VK_API_VERSION_1_3}},NULL,&instance));
    int rc=run(argc,argv);
    vkDestroyInstance(instance,NULL);
    return rc;
}
