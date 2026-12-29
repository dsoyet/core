# Windows 11 Enterprise LTSC 2024 · L0 / L1

## 镜像与部署

CS64 本地 ISO 根据 DISM 索引选择。[固定配置](config/ltsc.json) 对应 install.wim 索引 1，EnterpriseS，AMD64 en-US，10.0.26100.1742。离线 servicing 清单确认 KB5043080，RollupFix 26100.1742.1.10。索引 2 是 Enterprise N LTSC。另一张 IoT 介质同时包含 EnterpriseS、IoTEnterpriseS 和 IoTEnterpriseSK。zh-CN EnterpriseS 与 en-US 同版。26200.6584 和 26300.9457 的 Enterprise 和 IoT Enterprise 均非 LTSC。未改动介质或处理激活。

[离线构建](scripts/ltsc-build.ps1) 与 M1 共用[挂载、VHDX 校验、分区和 DISM 函数](scripts/offline.ps1)。宿主将 WIM 应用到 64 GiB GPT VHDX 的 NTFS 分区，另有 260 MiB EFI 和 16 MiB MSR。注入 w11 AMD64 viostor、NetKVM 100.101.104.28500，开启 Client-EmbeddedShellLauncher，预置应答文件、OpenSSH、公钥及应用。BCDBoot 之后校验 UEFI 回退文件，卸载并转换。QEMU 只连接固件、系统差分盘和数据盘，无安装 ISO。Windows 首次启动仍会显示 specialize 和 OOBE。

保留 Windows API、应用隔离、组件维护及安全服务。首次启动在客体内配置用户、服务和环境变量，以 SYSTEM 信任[固定 Venera 驱动包](config/v2/driver.json)的签名者并安装驱动。测试签名只写入此实验盘的 EFI BCD。WESL 写入时可能返回空值，按 SID 回读 Shell 路径和启用状态。临时 OOBE 账户需要 Windows 桌面，否则更新重启后会停在 cmd。开发账户只运行 Rust Shell。

QEMU 11.2.0 a1c87498d96e71d11e3cfbb2d0ae60a2f296062c，renderer 8bcec45ff8bd7e829522a245fb127079680c6980。核对两个发行包、运行清单及共同的 renderer DLL。使用 Q35、WHPX、host、8 vCPU、8 GiB、VirtIO VGA GL、blob、1 GiB hostmem、Venus、win32-vulkan。已检查 QEMU 未加载 SDL。

| 发行包 | SHA-256 |
|---|---|
| native-min.zip | 3B14DA2581488C5F57C546A6E098C8F9AA88F1F2B4BD637BD5939F0D270B4898 |
| renderer.zip | 564113B4F5155532260DDA30B229DBD3ABB9C8ADC898A5D1BC1AECE26240BC4F |

## 资源与兼容性

| 指标 | Validation OS V2.6 | Server Core M1 | LTSC L1 |
|---|---:|---:|---:|
| 只读系统链实占 MiB | 2833.81 | 7842.13 | 10948.19 |
| 已用内存 MiB | 604.94 | 1016.91 | 2634.36 |
| 进程 | 43 | 60 | 96 |
| 运行服务 | 30 | 40 | 74 |
| 冷启动至 SSH 秒 | 7.65 | 9.47 | 14.64 |
| Shell 工作集 MiB | 41.07 | 未部署 | 39.38 |
| Zed | DXVK | 未部署 | 应用本地 DXVK |
| Chromium HTTPS | 定向 WFP 规则 | 未部署 | 通过 |
| Chromium 下载 | 失败 | 未部署 | 通过 |
| Chromium WebGPU | 无硬件适配器 | 未部署 | 无硬件适配器 |
| 独立普通用户图形登录 | 受限令牌 | 无 GUI | core / 中等完整性 |

按 qemu-img actual-size 计算实占，排除运行写层和数据盘。V2.6 包含基盘、驱动和网络层，采用 [V2.7 历史测试](V27.md) 的 fd3fc0ff 样本及五次冷启均值。M1 复用 [V2 对照](V2.md) 的 VGA 样本 c486c6c8。内存按 8192 MiB 减客体可用物理内存估算，包含采样进程。V2.6 Shell 取 Nu ps 的 mem。LTSC Shell 使用 Get-Process WorkingSet64，冷启后、打开应用前采样一次。首次配置耗时不计入冷启，14.65 秒通过 SSH 检出 Shell 进程，含轮询误差。

## 实测

- 正式基盘首次配置仅允许显式网络转发。首次 SSH 和 Shell 分别在 112.15、155.53 秒检出。普通用户 core 在会话 1，独立 SID 和 C:\Users\core，非管理员。Shell 启动时检查完整性 RID 8192，加载 Vulkan、Venera ICD。Explorer 不在该会话运行。SSH 维护使用独立 coreadmin。
- Venera 0.2.5.193，PCI 1af4:1050。D3D11 和 D3D12 每项 12 次目标像素读回与 Present 成功。Vulkan 枚举 NVIDIA、Intel，在 RTX 4080 Laptop 的 Venus 上读到中心 ff0000ff、边角 ffff0000，完成 50 次 WSI 提交。三个窗口探针都在同一宿主 HWND 采到固定位置红蓝变化、收到 QMP 键盘与鼠标移动并正常关闭。未测实体键鼠。
- Zed v1.33.0 初始实验使用官方原版，日志已选 Venera D3D11，但窗口未完成首帧。仅设置 GPUI_DISABLE_DIRECT_COMPOSITION=1 仍停滞。加入 [V2 应用本地 DXVK 2.7.1](config/v2-dxvk.json) 后，原版 Zed 报告 Venus RTX 4080、非软件渲染。未替换系统 DLL。该对照定位到 GPUI 与 Venera D3D11 的交互，尚不能单独归因到驱动或应用。
- 普通用户下打开项目、中文 UTF-8 复制粘贴、保存及落盘核对通过。Zed 内 Nushell 0.118.0 执行 Git 2.56.1 的 clone、status、diff、两次提交和 clean 检查。Codex ACP 0.16.0 的真实线程显示两种 API Key 和 ChatGPT 登录入口，未提供凭据或发起推理。

## Chromium 162.0.8246.0 与 WebGPU 复现

使用[固定快照 1783273](config/v2-chromium.json)。首轮未加图形兼容参数，CDP 报告 Graphite 开启，窗口空白，截图、WebGL2 和 WebGPU 调用超时。正式配置沿用单个参数 `--disable-features=SkiaGraphite`，使用 GaneshGL。没有修改 Chromium 文件、关闭沙箱或注入 V2.6 WFP 规则。

- `task l1:test-browser` 在干净用户下载目录运行。CDP 仅经 SSH 回环转发，验证版本、目标枚举、创建关闭、导航、输入、网络事件、脚本、截图及退出。HTTPS example.com 返回 200、TLS 1.3。GPU 进程沙箱已启用，观察到具有 internetClient 和 privateNetwork 能力的低完整性 AppContainer。进程模块包括 Windows.Storage.dll。标准下载链接在 C:\Users\core\Downloads 生成 core-test.txt，13 字节，SHA-256 为 `457D45AEBF0555D0490EEC3FD2356E6ABBAC5AAE0BBCA19C373ED7E175A50178`。未使用重命名补丁或 CDP 指定目录。
- WebGL2 通过 ANGLE / Venera D3D11，动态三角形中心和边角读回、宿主屏幕红蓝变化、QEMU GPU 活动通过。WebGPU 项目仍使整套测试返回失败。打开 `file:///C:/Core/apps/browser-test.html?webgpu` 并调用 `animate("webgpu")`，默认和兼容请求均无适配器。`chrome://gpu` 概要显示硬件加速，但 Dawn 仅列出被阻止的 Microsoft Basic Render Driver。没有进入 WebGPU 设备创建、绘制、计算或动态 Canvas。
- `task l1:dxgi` 在同一本地图形会话使用独立子进程对照。不加限制时 Venera D3D12 加载成功，D3D12CreateDevice 返回 0，Feature Level 12_1，ResourceBindingTier 3。Chromium GPU 进程签名标志为 5，未观察到 venera_d3d12.dll。探针施加相同签名限制后，同一驱动加载失败（Win32 577），设备创建返回 0x887A0004。该限制足以复现驱动加载阻塞，探针未复制完整浏览器启动顺序，无法排除其他 Dawn 选择条件。独立 D3D12、Vulkan 和窗口呈现已通过。没有放宽签名策略或切换软件后端。

[结构化结果](evidence/ltsc/results.json) · [Zed、中文与 Git](evidence/ltsc/terminal.png) · [ACP 认证入口](evidence/ltsc/acp.png)。实测首次关机后宿主等待逻辑曾收到 qemu-img 的文本输出，随后单独启动了正常联网阶段。已改为静默创建并核对无额外输出，未再重复全量首启。最后一次 `task l1:stop` 正常关机，QEMU 退出码为 0。
