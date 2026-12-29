# Windows 图形共享与显示路径

## 取舍

保留 [Venera 0.2.5](https://github.com/Aleksanaa/Venera/tree/c71bd5dab85817490aac7e2b1ff83b3b2af72beb) 和 Venus。实测 SDL 的 GL 纹理路径未恢复 Venera 动态画面。独立 Vulkan 后端将合成好的单层画面复制到 HWND 交换链，见 [Core 实机记录](README.md#cs64-实机记录)。以下分析基于 [gfxstream f2a035a](https://github.com/google/gfxstream/tree/f2a035a1d2cbc05f77c235b4ea6654f0c2610ae5/host)、[Rutabaga 481477d](https://github.com/magma-gpu/rutabaga_gfx/tree/481477db08f02c1067011393c43551ee469a5eee)、[QEMU 6da210f](https://github.com/dsoyet/winq-emu-qemu/tree/6da210f0bc4863e38c8e52d7c1bb2a373e7eace9) 和 [virglrenderer f6b2373](https://github.com/dsoyet/winq-emu-virglrenderer/tree/f6b2373b275eb7554d5ede1b898df338920066b3)。

### 两条协议路径

- Venera 的 viogpu_device.h 将 capset 4 识别为 Venus。WDDM Flip 从分配取资源 ID、format、stride 和 offset。viogpu_command.cpp 发 SET_SCANOUT_BLOB 再发 RESOURCE_FLUSH，完成回调挂在后者。viogpu_vidpn.cpp 还会抑制重复刷新。收到命令、完成渲染和屏幕像素是三个不同的观测点。另有 [旧式 Blt 分支](https://github.com/Aleksanaa/Venera/blob/c71bd5dab85817490aac7e2b1ff83b3b2af72beb/kmd/yttrium/viogpu/viogpu3d/viogpu_device.cpp#L383)，在 Venus 上下文或 blob 源上会安排 CPU 复制。Core 的 DXGI 探针选 FLIP_DISCARD。仅凭宿主 GPU 复制不能断定整个客体合成过程没有 CPU 复制。
- QEMU meson.build 按 pkg-config 探测 rutabaga_gfx_ffi。Rutabaga 的 build.rs 可从 GFXSTREAM_PATH 链接 Windows 导入库，ffi/src/lib.rs 实现非 Unix iovec，其 rutabaga_init 显式关闭 external blob。QEMU 的 [rutabaga 设备](https://github.com/dsoyet/winq-emu-qemu/blob/6da210f0bc4863e38c8e52d7c1bb2a373e7eace9/hw/display/virtio-gpu-rutabaga.c) 选择 surfaceless。gfxstream-vulkan 是 capset 3，命令编码与 Venus 不兼容。该设备未分派 SET_SCANOUT_BLOB，显示模式的 FLUSH 通过 rutabaga_resource_transfer_read 读整帧到 pixman，headless 直接返回。因此切换设备还需要匹配的客体编码器、显示和同步适配。

### 跨 API 资源

1. gfxstream 的 vulkan/external_memory.cpp 在 Windows 优先选 OPAQUE_WIN32。HostAllocation 面向单堆单类型的软件设备，不能用作这里的硬件结果。vk_common_operations.cpp 导出分配并按需复制句柄。[每个分配、每类 NT 句柄只能导出一次](https://docs.vulkan.org/refpages/latest/refpages/source/VkMemoryGetWin32HandleInfoKHR.html)。向其他进程传递使用 DuplicateHandle，导入 GL 或 Vulkan 后仍由调用方关闭自己的 NT 句柄。virtio_gpu_resource.cpp 的 ExportBlob 对托管描述符用 release 将所有权移给 VMM，RingBlob 的共享内存和图像分配应分开处理。
2. [Vulkan 导入](https://docs.vulkan.org/refpages/latest/refpages/source/VkImportMemoryWin32HandleInfoKHR.html) 必须匹配物理 GPU。对 Vulkan 导出的 OPAQUE_WIN32，还要匹配 [allocationSize 和 memoryTypeIndex](https://docs.vulkan.org/refpages/latest/refpages/source/VkMemoryAllocateInfo.html)。同时传递设备及驱动标识、图像创建信息、绑定偏移、专用分配状态、当前布局与所有权。按实际格式、用途及 tiling 查询可导入性和专用分配要求。
3. color_buffer.cpp 仅在导入成功后确认 GL/VK 共享。gl/color_buffer_gl.cpp 根据实际分配设置 GL_DEDICATED_MEMORY_OBJECT_EXT，经 glImportMemoryWin32HandleEXT 导入，在纹理存储创建前设置 GL_TEXTURE_TILING_EXT。WINQ 的 vkr_win32_shim.c 在启用该 shim 时将外部图像改为 LINEAR。vkr_device_memory.c 的模拟 DMA-BUF fd 是 NT 句柄表索引。vrend_renderer.c 在 GL 缺少线性纹理支持时已有 PBO 路径，可按行距和偏移在 GPU 内复制。对线性资源需核对实际行距、首行偏移和末行边界，禁止按线性行读取 optimal 图像。

### 原生 Vulkan 显示实验的约束

- native_window/native_sub_window_win32.cpp 管理 Win32 子窗口。vulkan/display_surface_vk.cpp 用 HWND 创建 Surface。swap_chain_state_vk.cpp 核对队列展示能力、格式和色域、FIFO、BLIT_DST、TRANSFER_DST、COLOR_ATTACHMENT、尺寸及图像数量。单层无变换且满足格式条件时，display_vk.cpp 可直接 blit。多层或变换由 compositor_vk.cpp 采样合成。
- post_worker_vk.cpp 对每层借用图像。display_vk.cpp 的 ImageBorrower 负责队列族和布局屏障。blit 使用 TRANSFER_SRC_OPTIMAL，合成使用 SHADER_READ_ONLY_OPTIMAL，目标最终转 PRESENT_SRC_KHR。独立导入时需要生产方释放和消费者获取相匹配，跨设备提交须另行同步，读完再交还。不能用 UNDEFINED 转换保留已有源内容。仅有 blob 的宽高和行距时，尚缺 VkImage 元数据与同步协议，不能假定可以安全重建同一图像。
- virtio_gpu_timelines.cpp 按 ring 维护任务和 fence，遇未完成任务即停。映射到 WINQ 时应分别记录 guest fence、生产者完成、宿主读完及 present。交换链获取信号量跟随提交资源，[present 等待信号量按交换链图像索引复用](https://docs.vulkan.org/guide/latest/swapchain_semaphore_reuse.html)。OUT_OF_DATE、SUBOPTIMAL、最小化和关闭时须区分是否取得图像、信号量是否已触发，排空使用中的资源，再重建或释放。
- GL 共享纹理可沿用现有显示上下文。PBO 复制多一份纹理和一次复制。独立 Vulkan 需要交换链、队列、同步及窗口生命周期管理，可省去 GL 转换。各方案的实际显存与时延需同负载测量。

研究仅参照接口与行为，未复制上游实现。gfxstream 主体采用 Apache-2.0，Rutabaga 为 BSD-3-Clause，virglrenderer 主体为 MIT，所查 Venera 设备头为 MPL-2.0，QEMU rutabaga 设备为 GPL-2.0-or-later。依据 [Apache 兼容性说明](https://www.apache.org/licenses/GPL-compatibility.html)，不能假定 Apache-2.0 代码可直接并入 GPLv2-only 组合。本研究不随 QEMU 分发 gfxstream 或 Rutabaga。

## Windows 独立验证

在 CS64 运行 `pwsh -NoProfile -File tests/gfxstream.ps1`。脚本按上述提交检出两个原始项目，构建 DLL 和 `tests/gfxstream.c`，逐次核对 Vulkan 设备名，将本次哈希和日志写入 `dist/gfx-host/test-*`。使用 Git 2.56、MSVC 19.44、Windows SDK 26100、现有 Android NDK 30.0.16248370 的 clang-cl 21 Windows 目标、uv 临时 CMake 3.31.6 与 Ninja 1.11.1.4、Cargo stable 1.101。仅使用 NDK 的编译器。cl 直接编译上游会因 -Wno-macro-redefined 触发 D8021，头文件也含 #include_next。独立图形检测器依赖 Protobuf，构建后端时已关闭该选项。Rutabaga 未提供入库的 Cargo.lock，Core 用 tests/rutabaga.lock 固定本次 Windows 实验的依赖解析，构建前核对内容并使用 --locked。

| 无窗口测试 | RTX 4080 Laptop，Vulkan 1.4.341 | Intel RaptorLake-S Mobile，Vulkan 1.3.295 |
| --- | --- | --- |
| gfxstream 同进程初始化与销毁 | 2 次，OpaqueWin32 | 2 次，OpaqueWin32 |
| 每轮创建 320×240 BGRA8 图像并导出 NT 句柄 | type 3，关闭成功 | type 3，关闭成功 |
| gfxstream 全局 fence 回调 | 1、2 | 1、2 |
| Rutabaga surfaceless 初始化、获取 capset、全局 fence、结束 | 3，120 字节，回调 7，正常结束 | 3，120 字节，回调 7，正常结束 |

另取 6da210f 的 Windows UCRT64 编译参数和上述 FFI 头，virtio-gpu-rutabaga.c 通过 gcc -fsyntax-only。没有链接或启动 Rutabaga 版 QEMU。全局 fence 在空队列完成，仅验证回调和生命周期。表中未提交客体渲染命令，未测 HWND 或逐帧 GPU 同步。
