
# core — Project Specification

## 1. 项目定位

core 是一个基于 Windows Server Core 2025 的声明式、最小化 Windows 操作系统镜像构建项目。

通过 Windows 原生离线部署工具，从微软官方 install.wim 构建可直接启动的操作系统镜像，而不是通过传统 Windows Setup 安装操作系统。

项目追求：

- 操作系统最小化。
- 系统配置源码化。
- 构建过程自动化。
- 系统镜像可重复生成。
- 硬件能力最大化。
- 尽可能减少传统桌面组件和不必要的系统依赖。
- 探索基于现代底层图形 API 的自研 Windows 桌面环境。

本项目与 buildroot 项目独立维护，允许复用其虚拟化基础设施、GPU 修复成果和验收经验。

## 2. 工程原则

### 2.1 Spec-as-Source

- SPEC.md 为唯一权威设计规范。
- 设计变更须经用户批准。
- 实现细节由 Agent 自主决定。
- 修复实现偏差不修改 SPEC.md。
- 不提前实现后续阶段。
- 不持久化非必要的过程性文档。

### 2.2 最小化原则

最小化以下内容：

- 操作系统组件。
- 后台服务。
- 第三方依赖。
- 构建工具。
- 宿主机环境修改。
- 系统运行权限。
- 工程复杂度。

优先使用 Windows 原生 API、CLI、结构化数据和自包含程序。

除非实际需求必须使用，否则不引入大型框架。

不以破坏系统稳定性、驱动兼容性和必要安全机制为代价追求体积缩减。

### 2.3 自动化原则

所有正常构建、启动和验收操作均应能够通过 Taskfile 执行。

不得将人工操作 GUI 安装程序作为正常构建流程的一部分。

构建过程需要管理员权限时，应明确说明权限需求，不得擅自修改宿主机安全配置。

## 3. 基础环境

### 3.1 宿主机

使用现有 CS64 Windows 宿主机。

优先复用已经安装的工具：

- PowerShell
- DISM
- DiskPart
- BCDBoot
- reg.exe
- QEMU
- qemu-img
- Task
- Git
- GitHub CLI
- OpenSSH
- Python / uv（仅在必要时）

不默认安装 Windows ADK、WinPE、MDT、Packer 或其他大型部署工具。

### 3.2 Windows 源镜像

使用现有官方 ISO：

E:/HD/ISO/en-us_windows_server_2025_updated_dec_2026_x64_dvd_fb0e1986.iso

从 ISO 中读取 install.wim。

通过 DISM 查询镜像内容及版本索引，不硬编码未经验证的 Index。

默认选择：

- Windows Server 2025 Standard
- Server Core
- x86_64
- en-US

不得安装 Desktop Experience。

如果 ISO 不包含预期版本，停止并报告，不自行更换系统版本。

### 3.3 VirtIO 驱动

使用现有 ISO：

E:/HD/ISO/virtio-win.iso

仅选择实际需要的驱动，包括：

- VirtIO Block
- VirtIO Network

后续按阶段引入 VirtIO GPU / Venera。

不将整个 VirtIO 驱动集合无选择地安装到目标系统。

### 3.3.1 M2 Windows Server 2025 消费级设备兼容性

针对 AMD64 Build 26100 的 I226-V（125C）、ELAN06FA 和 MS_BTHPAN，按需比较微软客户端、服务器及 PE 镜像与 Intel 原包。记录来源、SHA-256、模型段、签名与依赖。离线差异仅供研究，不进入镜像。默认只读，不替换正常驱动。安装须有恢复路径、原始签名、系统和设备匹配，涉及签名策略、Secure Boot、启动配置、重启或断连风险须另行确认。分别记录绑定、真实功能及重启持久性，全部通过后才可用于重装或 ISO 集成。

### 3.3.2 M3 真机兼容性实验

两台实验机允许按 ELAN、两机 PAN、I226-V 顺序直接测试 M2 派生包并按需重启。保留原始驱动二进制和本地控制台恢复路径。修改的安装元数据须与上游签名区分，记录临时信任、启动配置及恢复条件。逐项清理临时配置并验证实际加载、真实功能、安全基线和重启持久性。未经完整验收不默认集成。

### 3.3.3 M4 Radeon 610M

在 192.168.1.3 的 Ryzen 9 7945HX 上优先复用用户导出的驱动，仅为 164E、3C5117AA、D8 核显建立显示驱动绑定。沿用 M3 安全和恢复条件，保留原厂二进制，排除控制面板、录屏、更新和无关服务。以重启后按硬件适配器验证 WDDM、Direct3D 11/12、Vulkan 和实际 GPU 工作为验收依据，核对 NVIDIA 原驱动及加速能力。

### 3.4 虚拟化环境

使用现有 QEMU + WHPX。

M0、M1 默认使用 Scoop QEMU 11.2.0。保留 buildroot 的 WINQ-EMU 修复版作为 M2 独立后端，不作为 M0、M1 的自动回退。

涉及的上游项目：

- dsoyet/winq-emu-qemu
- dsoyet/winq-emu-virglrenderer

具体使用的 Git commit、二进制路径和 SHA-256 必须记录。

不得覆盖宿主机现有 QEMU 或修改全局 PATH。

不得使用 TCG 作为正常验收的回退方案。

## 4. 镜像构建架构

### 4.1 基本流程

官方 install.wim
    -> 创建动态 VHDX
    -> GPT 分区
    -> DISM 离线部署
    -> 驱动注入
    -> 系统组件定制
    -> 离线注册表配置
    -> 项目文件覆盖
    -> 首次启动配置
    -> BCDBoot
    -> 卸载 VHDX
    -> 转换 QCOW2
    -> QEMU WHPX 验收

禁止以启动 Windows Setup 并模拟人工安装作为默认实现。

仅允许在宿主机挂载 ISO 读取源文件。

### 4.2 磁盘格式

构建阶段：

- 使用动态分配 VHDX。
- 使用 GPT 分区表。
- EFI System Partition：FAT32，默认 260 MiB。
- Microsoft Reserved Partition：16 MiB。
- Windows 系统分区：NTFS。
- 默认虚拟磁盘容量：64 GiB。
- 实验阶段不单独创建 Recovery 分区。

最终运行阶段：

- 默认转换为 QCOW2。
- 支持基于基础镜像创建差分磁盘。
- 基础镜像不得被日常实验直接修改。

### 4.3 UEFI

使用 QEMU 提供的 x86_64 EDK2 固件：

C:/ProgramData/Scoop/global/apps/qemu/current/share/edk2-x86_64-code.fd

默认使用：

- 只读 UEFI CODE。
- 不要求持久化 VARS。
- 不启用 Secure Boot。
- 不引入 TPM。
- 不依赖持久化 Windows Boot Manager NVRAM 启动项。

通过 BCDBoot 生成目标 EFI 分区引导文件，并验证：

EFI/BOOT/BOOTX64.EFI

必须能够在不挂载 Windows 安装 ISO 的情况下完成首次启动。

### 4.4 离线配置

尽可能在镜像构建阶段完成：

- DISM 驱动注入。
- Windows Feature / Capability 管理。
- 离线注册表修改。
- 服务启动配置。
- 环境变量。
- 应用程序部署。
- 系统配置文件部署。
- 首次启动任务配置。
- SSH 初始化配置。

无法离线完成的配置，放入明确的首次启动流程。

不得假设所有 Windows 配置均支持离线修改。

首次启动流程必须可追踪、可诊断、尽可能幂等，并在成功后清理临时安装任务和敏感信息。

### 4.5 宿主机安全约束

所有分区、格式化、镜像部署和注册表操作必须明确指向项目新创建的目标 VHDX。

每次执行具有破坏性的磁盘操作前：

- 验证磁盘文件的绝对路径。
- 验证磁盘与目标 VHDX 的关联。
- 验证磁盘身份。
- 拒绝操作物理磁盘。
- 拒绝操作宿主机系统分区。
- 拒绝操作其他虚拟机磁盘。

不得修改宿主机 BCD。

离线注册表 hive 必须使用独立临时名称加载，并在完成后卸载。

发生异常时必须清理挂载状态，不得遗留被锁定的镜像。

不得修改或使用之前 Windows 实验的 system.qcow2 和 2025.cfg 作为输出目标。

## 5. 虚拟机默认配置

- Machine: q35
- Acceleration: whpx
- Architecture: x86_64
- CPU: 8 vCPU
- Memory: 8 GiB
- Disk: VirtIO Block
- Network: VirtIO Network
- IP configuration: DHCP
- Display: 按构建阶段决定
- USB: 默认关闭
- Audio: 默认关闭
- CD-ROM: 默认不创建
- TPM: 不启用
- Firmware: UEFI

使用 -nodefaults，显式声明所需设备。

CPU 默认使用 -cpu host，强制 -accel whpx。

首次配置重启和正常系统重启均须在原 QEMU 进程内完成。移除跨进程重启变通逻辑。

SSH 默认映射：

127.0.0.1:2201 -> Guest:22

如需要 RDP，使用：

127.0.0.1:3391 -> Guest:3389

所有管理端口仅监听宿主机回环地址。

不得因测试方便将管理端口暴露到局域网或公网。

## 6. 目标系统最小化约束

默认不引入：

- Desktop Experience
- Windows Explorer 桌面 Shell
- Application Compatibility Feature on Demand
- Microsoft Edge 等浏览器
- Windows Media Player
- Media Foundation（非必要时）
- IIS
- Hyper-V
- WSL
- SMB Server（非必要时）
- 第三方 GUI 框架
- .NET Desktop Runtime（非必要时）
- Node.js（非必要时）
- Python（非必要时）
- 完整开发工具链
- Windows ADK

保留维持系统稳定运行所需的：

- NT Kernel
- Windows 原生服务管理机制
- Win32 基础能力
- WDDM 图形驱动基础设施
- 网络协议栈
- PnP
- 必要系统运行库
- Windows Servicing 基础能力

对 Windows 自带组件，优先依据实际 Feature、Capability、Package 和依赖关系判断是否可以移除。

禁止通过随意删除 WinSxS、System32、DriverStore 文件等方式进行不受支持的系统精简。

系统默认安全机制保持不变。后续如有特定精简需求，应单独验证并获得授权。

## 7. 项目结构

core/
    SPEC.md
    README.md
    TODO.md
    Taskfile.yml
    .gitignore
    config/
    scripts/
    overlay/
    tests/
    dist/

具体目录及实现语言由 Agent 根据最小充分原则决定。

不为目录结构本身增加无意义的文件。

构建产物统一存放于 dist/。

以下内容不得提交 Git：

- Windows ISO / WIM
- VHDX / QCOW2
- 第三方驱动二进制
- QEMU 二进制
- 下载缓存
- 临时构建文件
- 私钥
- 密码
- Token
- 包含秘密信息的无人值守配置
- 大型测试日志

Git 中仅提交项目源码、配置、补丁、测试及必要文档。

## 8. 自动化接口

提供以下 Taskfile 入口：

task doctor
    检查现有宿主机环境、工具版本和依赖。

task build
    离线生成当前阶段的系统镜像。

task boot
    使用 WHPX 启动指定镜像。

task stop
    正常关闭项目虚拟机。

task ssh
    使用 SSH 密钥登录当前虚拟机。

task test
    执行当前阶段的自动化验收。

task audit
    生成目标系统组件和运行状态审计。

task clone
    基于只读基础镜像创建实验差分磁盘。

task clean
    清理本项目临时构建产物。

具体参数和命名允许根据实际实现调整，但保持接口简洁、一致。

所有任务失败时返回非零退出码。

不得通过 task clean 删除原始 ISO、驱动源文件、用户数据或其他项目镜像。

## 9. M0 — 离线镜像构建

### 9.1 目标

在宿主机通过 install.wim 直接构建可启动的 Server Core 2025 QCOW2 镜像。

不使用 Windows Setup 进行完整安装，不挂载安装 ISO 启动客体。

### 9.2 实现要求

- 检查 Windows ISO 和 WIM 内容。
- 选择 Server Core 镜像。
- 创建独立动态 VHDX。
- 初始化 GPT 分区。
- 离线部署 Windows。
- 注入 VirtIO Block 和 Network 驱动。
- 生成 UEFI 引导。
- 配置无人值守首次启动。
- 初始化本地 Administrator 账户。
- 使用现有 SSH 公钥初始化远程管理。
- 安装并启用 OpenSSH Server。
- 设置必要的防火墙规则。
- 转换为 QCOW2。
- 使用标准 VGA 和 WHPX 启动。
- 完成 SSH 登录。
- 完成正常关机。

Administrator 初始密码在宿主机本地随机生成，不得输出到日志或提交 Git。

优先使用 SSH 密钥认证。

OpenSSH 优先离线安装。若缺少匹配的组件源，允许在客体首次启动后通过受支持的方式安装，并记录额外下载依赖。

### 9.3 验收条件

- 整个镜像构建过程在宿主机执行。
- 客体不需要 Windows 安装 ISO。
- 正常进入 Server Core。
- 确认未安装 Desktop Experience。
- 确认 VirtIO 磁盘和网络驱动正常。
- SSH 密钥登录成功。
- 宿主机与客体身份可明确区分。
- WHPX 加速生效。
- 正常关机并再次冷启动。
- 连续两次冷启动通过 SSH 验收。
- 首次配置原地重启后，通过 SSH 连续正常重启五次。核对 QEMU PID 和创建时间不变、客体启动时间更新，逐次验证 SSH、VirtIO 磁盘与网络。
- 可以由 Taskfile 从原始 ISO 重新构建。
- 不修改现有 Windows 虚拟机及物理磁盘。

### 9.4 测量指标

记录：

- 构建总耗时。
- DISM 部署耗时。
- VHDX 转换耗时。
- 首次启动耗时。
- 冷启动至 SSH 可用耗时。
- QCOW2 实际文件大小。
- Windows 分区实际使用空间。
- 空闲及已用内存。
- 空闲 CPU 占用。
- 已安装 Feature、Capability 和驱动数量。
- 运行中的服务及进程数量。

M0 建立未主动精简的 Server Core 基线。

## 10. M1 — 最小系统与 Nushell

### 10.1 目标

在 M0 基础上构建适合后续原生应用开发的最小化 Windows 系统。

### 10.2 实现要求

- 审计已安装系统组件。
- 审计自动启动服务。
- 审计计划任务及后台进程。
- 依据实际依赖关系移除可安全移除的非必要组件。
- 引入 Nushell。
- 配置 UTF-8。
- 配置 Nushell 作为日常交互 Shell。
- 保留 PowerShell 供 Windows 原生管理和维护使用。
- 允许通过 SSH 直接进入 Nushell。
- 将全部系统精简操作纳入构建配置。

不得完全移除 cmd.exe 或 PowerShell 等仍被系统维护流程依赖的组件。

### 10.3 验收条件

- M0 全部回归通过。
- Nushell 交互及脚本运行正常。
- UTF-8 文件读写正常。
- 结构化数据和流程控制正常。
- Windows 服务管理、网络和文件系统正常。
- DISM 组件维护功能正常。
- VirtIO 驱动和 PnP 正常。
- 报告 M0 到 M1 的组件及资源占用差异。

不得为达到预设体积目标而破坏功能。

## 11. M2 — Windows 虚拟 GPU

### 11.1 背景

此前 buildroot M2.3 已取得以下成果：

- WINQ-EMU Venus Vulkan 硬件加速可用。
- Linux 默认 DMA-BUF 呈现已经修复。
- Windows Venera 原始 QEMU 死锁已经解除。
- Windows D3D11、D3D12、Vulkan 实际绘制和读回曾通过。
- Windows Desktop Experience 桌面仍然黑屏。
- WINQ-EMU 的 WHPX 重启异常留待 M2。届时评估将图形补丁移植至 QEMU 11.2.0，并回归已有 Linux 和 Windows GPU 功能。

本阶段验证 Server Core 是否能够消除或简化 Windows 图形呈现问题。

不能预先假定 DWM 已移除，也不能预先假定黑屏由 DWM 或 Explorer 导致。

### 11.1.1 M2.0 — Windows x64 QEMU 11.2.0 统一构建

先从官方 v11.2.0 标签固定源码提交，复用现有 MSYS2 工具链构建未修改基线并验证 WHPX。若与 Scoop 稳定性不同，先定位编译参数、依赖及补丁差异，通过后再移植图形功能。

核实 WINQ-EMU 11.0.0 实际基点与有效差异，在 dsoyet/winq-emu-qemu 独立分支 winq-11.2 依次移植 Windows 宿主兼容、VirtIO GPU、VirGL、Venus 所需的共享显存、资源导入导出及 SDL 支持。逐项排除上游已有修改、无关 WHPX 改动、纯诊断和非必要 Venera 实验。固定 dsoyet/winq-emu-virglrenderer 已验证的 Buildroot M2.3 修复提交，仅在必要时独立修复。关键补丁逐步回归，保留原分支历史。

- 官方基线与集成版均使用 M1 只读基础盘和独立差分盘，强制 -accel whpx -cpu host。首次初始化重启和随后至少五次正常重启须保持 PID 和创建时间不变，逐轮验证客体启动时间、SSH 密钥、VirtIO Block 和 Network，再验证连续两次冷启动和正常关机。禁止 QMP 退出重启或 TCG 回退，禁止 Unexpected VP exit code 4 和 WHPX 指令解码异常。
- 集成版在最终 Windows 回归前，复用 Buildroot 已验收镜像及程序，以独立目录、端口和实例验证 Linux VirGL OpenGL 硬件加速、Venus Vulkan 双 GPU 枚举、RTX 4080 Laptop 和 Intel 分别绘制读回、GL/Vulkan 并发、默认 DMA-BUF 实际连续动态呈现、Niri 窗口管理与滚动换列、Vulkan 窗口关闭重建、资源释放和 fence 同步、Zed 原生 Wayland Vulkan。核对宿主 GPU 活动与真实像素，禁止以软件渲染或 wl_shm 回退通过验收。
- 上述两类回归全部通过方可完成 M2.0。之后可用独立差分盘初测 Venera 安装加载、卡死、SSH 持续可用性、Vulkan 枚举和 Direct3D/Vulkan 离屏绘制。Venera 0.2.5 安装和后续驱动测试允许在专用实验客体差分盘内按需自动启用 Windows Test Signing。不得修改宿主、只读基础盘、正式镜像默认安全机制或关闭 Defender、防火墙等无关安全功能。黑屏或 WDDM 呈现故障保留最小复现及诊断，不阻塞 M2.0。
- Core 仅维护 Taskfile 构建与验收编排、版本固定和必要文档。记录源码与补丁来源、工具链及依赖版本、编译参数、步骤、二进制 SHA-256、运行时 DLL 和分项回归结果。实验输出隔离在 dist 下，不修改 Scoop、全局 PATH、Buildroot 源码、配置、镜像、工具、既有二进制或依赖版本。

### 11.2 M2.1 — 驱动及离屏渲染

使用独立差分磁盘测试 Venera。

优先复用经过验证的 WINQ-EMU 修复版。

确认：

- Venera 驱动能在 Server Core 安装和加载。
- PnP 设备状态正常。
- 枚举宿主机可用 GPU。
- Vulkan 物理设备枚举。
- NVIDIA RTX 4080 Laptop GPU 实际硬件渲染。
- Intel GPU 渲染（设备可用时）。
- Direct3D 11 实际着色器绘制。
- Direct3D 12 实际着色器绘制。
- Vulkan 实际着色器绘制。
- 渲染目标像素读回正确。
- 宿主机 GPU 引擎活动与客体测试对应。

禁止采用 WARP、SwiftShader 等软件渲染结果作为硬件加速通过依据。

### 11.3 M2.2 — 实际窗口呈现

开发最小原生图形验收程序。

优先使用：

- Rust
- windows-rs
- winit
- wgpu

必要时直接使用 D3D11、D3D12、DXGI 和 Vulkan API，以隔离框架自身的影响。

分别测试：

- 普通 Win32 窗口。
- D3D11 Swap Chain。
- D3D12 Swap Chain。
- Vulkan Win32 WSI。
- wgpu DX12 Backend。
- wgpu Vulkan Backend。
- 无边框全屏。
- 驱动支持的独立翻转呈现路径。

检查：

- DWM 是否存在及运行状态。
- 实际使用的窗口合成和呈现路径。
- 客体渲染结果。
- 客体窗口像素。
- QEMU scanout。
- 宿主机 SDL 窗口实际像素。
- 连续画面更新。
- 窗口调整尺寸。
- 窗口关闭及重新创建。
- GPU 资源清理。
- 冷启动、关机及连续重启。

仅 Present 返回成功不视为实际呈现成功。

必须通过宿主机可见画面的动态像素变化证明呈现正常。

### 11.4 M2.3 — 故障修复

如果 Server Core 仍出现黑屏：

- 分离应用渲染、共享资源、WDDM、scanout 和宿主显示环节。
- 定位实际黑帧首次出现的层级。
- 检查共享显存导入和导出。
- 检查 Vulkan 内存类型、资源布局、同步机制、fence 和队列状态。
- 检查 Venera 显示驱动与 WINQ-EMU 的协议交互。
- 区分 GPU 呈现异常与 WHPX CPU 执行异常。
- 记录可重复的最小故障案例。

需要修改上游时：

- 使用对应 GitHub fork。
- 固定依赖提交。
- 将独立修复整理为独立 commit。
- 保留构建与回归入口。
- 不混合无关修改。
- 不直接覆盖已经验证的上游二进制。

不得为了消除黑屏而默认启用软件渲染或安装完整 Desktop Experience。

## 12. M3 — 最小原生桌面 Shell

### 12.1 前置条件

M2 的实际硬件加速窗口呈现必须通过验收。

否则暂停 M3，并继续解决底层图形问题。

### 12.2 技术栈

优先使用：

- Rust
- windows-rs
- winit
- wgpu
- Direct3D 12
- Vulkan（可选）
- Windows 原生窗口管理 API

不默认引入：

- Electron
- WebView2
- Qt
- GTK
- WPF
- WinUI 3
- Tauri

### 12.3 目标

开发一个适用于 Server Core 的最小桌面 Shell。

它替代传统 Explorer 桌面体验，但不预设能够替代 Windows 底层窗口合成机制或 WDDM。

第一阶段仅实现：

- GPU 加速桌面窗口。
- 应用启动器。
- 进程及窗口列表。
- 全局快捷键。
- 窗口焦点控制。
- 窗口尺寸与位置控制。
- Terminal 启动。
- 系统关机与重启。

后续探索：

- 类似 Niri 的滚动式窗口布局。
- GPU 原生 Terminal。
- GPU 原生文件管理器。
- 原生文件选择器。
- 自定义快捷键系统。
- 无传统 Explorer 的日常应用环境。

具体交互和界面设计在启动 M3 前另行确定。

## 13. M4 — 日常应用兼容性

在 M3 稳定运行后，探索：

- 原生 Rust GUI 程序。
- Zed 或其他编辑器。
- Chromium 类浏览器。
- GPU 加速 Terminal。
- 文件管理器。
- 中文输入法。
- 高性能媒体应用。

各应用单独验证其在 Server Core 上所需的运行时组件。

遵循按需增加依赖原则。

不得为简单应用兼容问题直接恢复完整 Windows Desktop Experience。

如目标应用确实依赖缺失系统组件，应先记录最小必要依赖，再决定是否引入。

## 14. 可重复构建要求

项目必须记录：

- Windows ISO SHA-256。
- WIM 镜像版本及索引。
- VirtIO 驱动版本及 SHA-256。
- Windows Feature / Capability 定制配置。
- 构建脚本版本。
- QEMU 与 WINQ-EMU 版本。
- 上游源码提交。
- Venera 驱动版本。
- 第三方应用版本。

可重复构建指使用相同输入和配置能够得到功能及组件状态一致的系统。

不要求首次启动后的 Windows 磁盘达到逐字节完全相同，因为 SID、设备状态、注册表时间戳等可能自然变化。

允许通过缓存提高构建性能，但不得依赖不可重建的手工系统修改。

## 15. 验收报告

每个阶段结束时生成必要的机器可读报告，存放于 dist/。

内容包括：

- 实际构建配置。
- 构建耗时。
- 系统资源占用。
- 驱动与组件清单。
- 自动化测试结果。
- 失败项。
- 尚未验证的功能。
- 已知限制。
- 与上一阶段的变化。

不得将部分成功描述为完整通过。

未通过的工程问题记录在 TODO.md。

完成当前阶段后停止，不提前实现下一阶段。

## 16. Git 管理

项目仓库名称为 core。

提交前必须：

- 检查 Git 工作区。
- 检查 .gitignore。
- 确认不存在密码、私钥和 Token。
- 确认没有 Windows 镜像及第三方大型二进制。
- 执行当前阶段的验收。
- 整理 README 中的实际使用方法。
- 保持提交内容与当前阶段对应。

用户明确要求提交时再执行 Git commit 和 push。

## 17. V0 — Validation OS 独立实验

Server Core M1 保持默认。仅在本机用于开发、驱动验证和兼容性研究，不分发系统镜像。保留 M0/M1/M2.0 接口及只读基线。V0 配置纳入版本控制，产物、日志、状态和报告隔离在 dist/v0。Task 提供独立构建、启动、验收、审计和对照入口。

- 核验本地微软 2026.11 AMD64 en-US 26100.10068 ISO 的哈希、索引、启动模式和实际目录。机器清单包括 WIM 大小、CAB 大小及类别、PKG 包含关系、GenImage、Image Builder CLI 和 Modular SDK。优先用 GenImage 显式选择硬盘索引及最少组件，禁止默认全选 Common。保留启动、输入、基本显示、PnP、VirtIO 存储与网络、DHCP、Win32、SSH、关机和重启。默认不加 apps、传统托管运行时、PowerShell、多媒体、外设扩展、无线、远程桌面、图形扩展、Hyper-V 或测试框架。例外须记录实测依赖。审计安全状态，不降低安全配置。
- 遵循第 4 节磁盘安全与清理要求，使用宿主 DISM 部署至新动态 VHDX，复用 virtio-win、BCDBoot 及转换流程。验证 EFI 回退，无安装介质、RAMBOOT 或持久 VARS。只读 QCOW2 上用独立差分盘。禁止修改宿主 BCD、物理盘、其他 VM 及宿主安全策略。
- 按第 5 节，官方源码 11.2.0、标准 VGA、仅回环 2202 转发 SSH。优先使用内置 sshd，自动启动、本机公钥认证、每盘独立主机密钥。镜像与源码不含密码或私钥。复用 M1 校验的 Nushell 0.118.0，配置 PATH、UTF-8 和默认 SSH Shell。验证官方启动命令，保留 cmd 维护入口，基础通过后尝试本地 Nu。记录登录、会话、Winlogon、DWM、进程、SCM 及电源操作。
- 从原始 ISO 可重复构建。实机验收 WHPX 启动、内核、两种 VirtIO 设备、DHCP、路由、DNS、HTTPS 证书验证、公钥、真实 PTY、UTF-8 读写、结构化数据、管道、流程控制及外部 Win32 程序。连续五次正常原地重启须核对 PID、创建时间不变和客体重新启动，再正常关机并连续两次冷启动。逐轮核验用户文件、注册表、Nu 配置及主机密钥持久化。官方通过后才用 M2.0 集成版 6da210f0 / f6b2373b 补测启动。
- 尽可能生成对应 API Surface，分析 Nu 导入及网络、文件、进线程、服务、控制台 API，区分静态和运行证据。记录维护、更新、连续运行限制和未验证事项。相同官方 QEMU、硬件及采样方法对照 M0/M1，区分原始与定制 WIM、QCOW2 分配和分区占用，报告组装、部署、转换、总构建、首次 SSH、平均冷启和重启时间，空闲内存及 CPU、系统文件、DLL、包、驱动、运行服务、进程数和兼容性差异。无体积硬指标。

本轮止于 V0，不改上游、不做 GPU、Venera 或桌面专项，不提交推送。

## 18. V1 — Validation OS 最小 GPU 图形环境

V0 固化后开展。Server Core M1 保持默认，保留 M0/M1、M2.0 回归和 V0 只读对照。沿用第 17 节用途、安全、构建、持久化和五次原地重启、两次冷启动验收。独立 dist/v1、只读基础盘和实验差分盘。固定现有 ISO、Nu、VirtIO、内置 SSH、WHPX host 和 WINQ-EMU 11.2.0（6da210f0 / f6b2373b），核对源码、驱动版本及交付哈希，复用现有工具。

1. V1.1 从 ISO 审计图形、驱动、PnP、设备、OpenGL、GDI+、主题、字体、COM/OLE 的 CAB 内容与 PKG 依赖。逐项添加，完整 graphics.pkg 仅限独立诊断。记录所选及自动语言/WOW64 包、DLL、驱动、服务、进程、API、体积和内存变化。标准 VGA 实测 Win32 窗口显示、键鼠、关闭、Direct3D/DXGI 加载及枚举。核对 dwm.exe、DWM 进程、Winlogon、会话、窗口站、交互桌面、WDDM 和实际呈现路径。优先测试无 DWM 的自然配置，按实测判断依赖，禁止强制删文件或结束关键进程。
2. V1.2 优先评估离线注入，仅在专用差分盘内按需启用测试签名，自动完成 Venera 0.2.5 注册和初始化。验证 VioGpu3D 加载、PnP 正常、WDDM 适配器、SSH、冷启动、关机和原地重启，无卡死、VP exit 4 或解码错误。
3. V1.3 复用 Windows 探针，分别记录枚举、硬件设备创建、实际绘制和中心及背景像素读回。D3D11 编译执行三角形着色器，D3D12 验证队列、PSO 和 fence，Vulkan 验证 loader、ICD、显存、队列同步和 SPIR-V，NVIDIA 与 Intel 分别重复绘制。关联宿主 QEMU GPU 引擎活动，软件后端仅供诊断。
4. V1.4 离屏通过后直接用 Win32 分测 D3D11/12 DXGI Swap Chain 和 Vulkan Win32 WSI，普通窗口、无边框全屏和支持时的 Independent Flip。持续绘制动态几何，核对渲染目标、Present、窗口、共享资源、同步、scanout、宿主 SDL 连续实际像素变化，验证缩放、键鼠、关闭、资源释放与重建。禁止用读回、CPU 传输或远程桌面替代呈现。
5. V1.5 直接 API 通过后宿主编译 Rust windows-rs、winit、wgpu 程序，客体仅部署运行文件。DX12 和 Vulkan 分别验收 Surface、连续绘制、交互、释放重启及真实动态画面。硬件绘制、正确读回和实际动态呈现全部通过才能完成 V1。

沿用 V0 加法组装，保留防火墙和默认分页。不恢复更新或 Defender，不默认加入完整 apps.pkg、Explorer、桌面、PowerShell、.NET、WPF、WebView、音视频、蓝牙、相机、无线、打印、RDP、HLK。例外须证明最小依赖。以相同探针和虚拟化版本对照 Server Core 与既有桌面实验，分离运行库、服务、内核及用户驱动、ICD、适配器、版本和显示路径故障。上游修复仅限对应项目独立实验分支，禁止覆盖共享工具和固定版本。

全部通过后逐个移除候选 CAB 并复验。Task 提供独立构建、启动、回归、图形验证、审计和对照。按 V0 口径比较资源，另分列分页和系统文件、空闲 GPU 及应用启动耗时与占用，无体积指标。保留失败证据与分层状态。不做 Shell 或日常应用。授权按逻辑提交、推送并核对远端，阶段性成果不得标为完整通过。

### 18.1 V1 图形虚拟化完善与验收

优先探索 Validation OS。第 18 节固定版本为对照，允许在其独立分支修复 WINQ-EMU QEMU 和 renderer。保留 VirGL、Venus、SDL 和 Linux 既有能力，不覆盖共享工具和正式镜像。固定研究 gfxstream、Rutabaga 和 NVIDIA 示例的版本并核对许可。独立探针验证双 GPU 的 Win32 外部显存、跨设备与进程、GL 互操作、布局、同步、句柄和 HWND 像素。允许可选原生 Vulkan 显示实验，优先同 GPU 共享或 GPU 内复制，处理 resize、重开、重启和销毁。验证实际资源属性、所有权、同步和生命周期。保留首次失败及崩溃证据。

并行实验隔离源码、构建、差分盘、端口及 QMP，独占真实窗口和性能采样。测试签名仅限实验差分盘。以声明式 CAB 对照无 DWM 与 DWM，完整 graphics.pkg 仅诊断。三种 API 和后续 Rust 双后端均须验证真实宿主动态像素、键鼠、缩放、多窗口、关闭重开。要求连续五次原地重启、两次冷启、正常关机，无已知死锁、renderer 崩溃或持续异常资源增长。

独立交付可复建后端及 SHA-256。用既有 Buildroot 镜像回归双 GPU、VirGL、Venus、默认 DMA-BUF、Niri、Zed、EGL/Vulkan 并发、动态显示、窗口重建与生命周期。按相同配置对照 V0、原 V1 最小候选、最终 V1 和 M1，在第 17、18 节指标外记录 CAB 数、显存、首帧时间、帧率、帧延迟、像素传输方式及持续稳定性，区分未测与失败。

## 19. V2 — Validation OS 最小开发桌面

沿用第 17、18 节隔离、安全、硬件证明与持久化要求，保留历史入口、镜像和 Buildroot。CS64 上独立工作树、构建、端口与差分盘，独占窗口采样。仅直接阻塞应用时修复图形底层并回归 Buildroot。不改宿主安全、默认后端或共享构建状态。不引入传统桌面、更新、Defender、Store、非必要运行时和媒体功能。新增系统组件须有最小依赖证据。

- V2.0 核对 core 09e039e、v1-scanout f44472bae、v1-blob ff016af 及 display.zip SHA256 5C9F3F900E60F9B43C08A36B8DC01741417B5CB1FB0A6A4D195DD7D489A30ECC。固定源码、官方软件包、Venera 实际驱动和候选修复的来源、校验与安装。自原始 ISO 加 Apps、PnP、Graphics、Graphics-UXTheme、TerminalServices，保留 DWM，测试签名仅限 Venera 实验差分盘。
- V2.1 本地会话自动启动 Rust winit/wgpu/windows-rs Shell，配置硬件 DX12/Vulkan、背景、应用和全局快捷键，含非 Super 入口。实测按键截获、启动、查看与切换窗口、关机重启、退出维护与独立 SSH。复用 Win32 和 DWM，无自研合成器或完整任务栏。
- V2.2 优先官方 Windows Zed。检查 PE 普通和延迟导入、动态 DLL、API、DirectWrite 字体、GPU、用户路径、TLS。实测项目、文件、缩放输入、剪贴板编辑保存、退出重开、磁盘内容、多窗口及宿主动态像素和 GPU。定位具体失败后才考虑最小 CAB 或独立 dsoyet/zed core 分支，保留 buildroot。
- V2.3 尽量以普通用户运行，调查登录与实际权限并披露限制。Zed 中验收 Nushell 终端、UTF-8 中文、Git clone/status/diff/commit、真实 Codex ACP 初始化、Agent 面板、Thread 和认证提示，不访问真实账号凭据或推理。验证 CA、OpenSSH Client 和受控远程构建测试。
- V2.4 固定可信 Chromium，独立 Profile，保留 Sandbox 和证书验证，CDP 仅回环，外部经显式 SSH 转发。验证原生窗口、合成、JS/Wasm、本地 HTML/CSS/JS、HTTPS、下载、WebGL/2、WebGPU。记录 chrome://gpu、GPU 进程、适配器、ANGLE、Dawn、Device、D3D12/Vulkan。WebGL2 和 WebGPU 各自动态三角形、像素读回、宿主动态画面和 GPU 活动，拒绝软件路径。CDP 验收版本、Target 枚举创建关闭、导航、求值、DOM、网络事件、输入、截图与进程生命周期。
- V2.5 声明式构建系统、软件、服务、环境与启动配置，只读基础盘，优先独立持久盘保存项目及各应用、SSH 用户数据，验证系统替换。Task 统一 build/run/ssh/stop/test/audit/compare。不得提交凭据、私钥、Profile、运行日志、镜像或大型二进制。

验收 WHPX host、VirtIO 块和网络、SSH、Nu、HTTPS、Venera 三 API 硬件动态显示、五次原地重启、两次冷启、正常关机及上述开发流程。对照 V0、V1、V2、M1 的定制 WIM、基础盘及数据盘实占、系统及各应用内存、空闲 CPU/GPU、显存、DLL/CAB/驱动/服务/进程数、启动、桌面首帧与应用冷启动。提供实际报告、结构化结果、必要截图和失败复现，区分未测、失败与通过。授权分批提交推送并核对。

## 20. V2.6 — 应用兼容与资源核算

从 core 806dd8c、九 CAB V2、QEMU f44472bae、renderer ff016af 和 Buildroot 已验收镜像独立演进。继承第 19 节安全、持久化和开发工作流验收。保持宿主策略、沙箱、防火墙、证书验证、签名策略和下载安全检查。不覆盖正式镜像、工具或数据，不影响 M5.1，不开展 V3。

- A 定位 Chromium 网络服务令牌、能力 SID、WFP 与网络隔离的实际阻断条件。最小系统配置优先。实测 DNS、HTTP、HTTPS、Fetch、WebSocket、CDP 网络事件及有效、无效证书。
- B 复现 Windows.Storage 占位符接口 0x8007007f，保留目标权限、文件冲突与来源安全标记。验证 HTTP/S 下载事件、不同大小与中文名、散列、冲突、取消、拒写和浏览器重开。禁止全局替换或模拟 API 成功。
- C 独立探测 Dawn D3D12 和 Vulkan，核实设备身份、真实能力与选择策略。至少一种硬件后端在 Chromium 完成 Adapter、Device、顶点与片元绘制、纹理与缓冲读回、Compute、多上下文动态 Canvas、宿主像素与 GPU 活动及重启释放。
- D 在独立普通 SID、配置文件和交互桌面运行 Shell 及全部开发应用。管理员仅经 SSH 或授权维护，验证私有目录隔离。若组件缺失，保留受限令牌并提供依赖和最小复现。
- E 逐包审计 DLL、驱动、服务和进程及官方维护依赖，区分系统、CAB、Venera、各工具、元数据、运行写入与 QCOW2 实占。保留只读基础盘和独立持久数据盘。

## 21. V2.7 — 原生 Win32 Vulkan 显示

QEMU 11.2 WHPX 通过正式显示选项选择 ui 后端。单一 HWND 跨 UEFI、Boot Manager、VGA、VirtIO 2D、3D、重启至关机。仅二维帧允许 CPU 上传。设备、renderer、导出与同步、显示和输入分离。Venera 共享 NT 句柄验证设备、内存类型、格式、布局、偏移、步长及所有权，GPU 内拷贝或直接共享。处理跨上下文信号量、fence、异步提交、交换链重建、释放和设备丢失。VirGL 可用 WGL/EGL 和 GPU 内共享或转换。保留传统自动化。

- 原生消息与 Raw Input，绝对和相对鼠标、捕获释放、滚轮、DPI、缩放、全屏、最小化恢复、焦点与修饰键释放、重复键、系统组合键、关闭，保留 QMP。实测窗口输入，协议、合成事件、离屏结果与 GPU 计数均不能替代实际交互及宿主动态像素。
- 独立兼容和无 SDL 最小构建。后者关闭 SDL、GTK，审计静态和延迟导入、传递依赖、运行模块和发行清单，无 SDL 文件实测。保留必要 GLib 和 OpenGL。
- 同配置对照原双窗口、兼容版原生和最小版。Windows 验收 Venera 三 API 动态呈现及第 20 节。Linux 独立回归 M0 至 M4，含启动关机、systemd、普通用户与网络、双 GPU VirGL/Venus、Niri 默认 DMA-BUF、Wayland WSI、并发和回收、键鼠、Zed GPUI 编辑保存、Nu、Git、ACP 初始化及认证界面。M5.1 可选。
- V2.6-F 两客体覆盖 RTX 4080 Laptop 和 Intel，连续原地重启至少 20 次、冷启至少 5 次，窗口和交换链压力、多窗口负载建议累计至少两小时。追踪显存、句柄分类、fence 收发、上下文及导入释放、黑屏旧帧、死锁、WHPX 异常与关机，保留首次失败。重复测量依赖数量体积、内存、CPU/GPU、首帧、帧率和帧时分布、提交与同步等待、复制次数。实际到屏延迟仅按可靠测量单列。
- 隔离源码分支和构建，独占窗口及性能验收。交付两种 QEMU、独立 renderer、V2.6 镜像、自动构建切换、版本与 SHA-256、实测报告及失败复现。保留上游历史和许可证，提交推送并核对远端。

## 22. L0 / L1 — Windows 11 Enterprise LTSC

独立 LTSC Profile，保留 M1、Validation OS、Buildroot 及默认配置与磁盘。L0 扫描本地 ISO，用 DISM 元数据选择最新 en-US AMD64 Enterprise LTSC，区分 IoT 和普通版本，固定索引、版本、语言及 SHA-256。复用离线 GPT/UEFI 部署、VirtIO、密钥 SSH、首次启动、只读 QCOW2 基盘、独立写层和持久数据盘。不处理激活，不修改宿主安全策略。保留正常 Windows API、Winlogon、DWM、WDDM、AppContainer、WFP、用户权限和组件维护。仅实验客体允许测试签名。使用第 21 节固定无 SDL QEMU 11.2 WHPX host 和 renderer，验收 Venera/Venus 三 API 硬件绘制、读回、宿主动态呈现、键鼠与正常关机。

L1 以独立普通用户本地图形登录，优先 Shell Launcher 运行 V2 Rust Shell，保留启动器、热键、切换、关机重启及独立管理通道。沿用 V2 软件版本，优先未修改发行版。验证中等完整性、Zed GPU 项目编辑保存、中文、剪贴板、Nu 终端、Git、真实 ACP 初始化和认证界面，不登录。核验 Chromium 沙箱、HTTPS、Windows.Storage 下载、网络隔离、WebGL2、Dawn/WebGPU 绘制计算及动态 Canvas、CDP。记录阻塞复现、实测边界及与 V2.6、M1 的单次资源对照。深度裁剪、性能优化和长测另行处理。

## 23. S2 — Server Core 原生开发桌面与 Venera 签名兼容性

从 bf33de75、Server 2025 Standard Core M1 和第 21 节无 SDL 交付包出发，独立 Profile、实验差分盘和 DISM 离线构建，保留历史镜像、配置、用户数据、CBS 维护及宿主安全。仅按实际缺失引入匹配的官方组件并记录开销，不安装 Desktop Experience 或 Explorer 桌面。WHPX host、VirtIO 块与网络、单窗 win32-vulkan，验证 Venera 三 API 硬件绘制读回、宿主动态像素、键鼠与正常关机。仅独立实验客体允许测试签名。

独立普通 SID、Profile 与正常交互登录自动启动第 19 节 Shell，保留启动器、热键、切换、Nu 终端、退出关机及管理员密钥 SSH。沿用开发工具版本，优先原版。验证 Zed 项目与中文剪贴板编辑保存、Git、真实 ACP 初始化和认证界面（不登录），Chromium 正常沙箱、GPU 进程、HTTPS、下载散列、WebGL2 与 CDP。单次采样磁盘、内存、进程、服务和冷启，与 V2.6、L1 既有结果对照。长期稳定性、重复重启、优化及深度裁剪延后。

固定 Chromium、Dawn 与 Venera，复现 GPU 进程签名限制，核实 577、UMD 与 ICD 加载及包和文件签名。研究微软正式签名、Dawn Vulkan 与受支持驱动布局，保持沙箱、签名验证和代码完整性，不用软件替代硬件，不购买或提交认证。可行时先在单一底座验收真实 WebGPU Adapter、Device、动态 Canvas、渲染与计算读回、宿主动态画面和 NVIDIA 活动，再简验其他底座。外部阻塞交付复现、证据与路线，不阻塞 S2。

## 24. V2.9 — Server 2025 Venera 兼容与 QEMU 发布

CS64 使用用户已备份的原始 2025.cfg 与 system.qcow2，授权直接读写、修正配置、客体驱动和必要系统设置。无需差分盘、快照、额外备份、重装或制镜。单实例独占磁盘，切换版本或改磁盘配置前正常关机。仅回环转发 SSH 和 RDP。保留登录认证和安全机制，不接触密码，必要时由用户手动登录一次。不得改宿主 USB 驱动、安全或虚拟化设置。

复用 V1、V2.7 和发布缓存，从 11.2.0.2 最小对照定位 Blob 创建、共享映射、renderer、Vulkan 外部内存及协议问题。区分登录冻结、旧帧、Win32 焦点和键鼠、Input Core、PS/2 和安全桌面路径。保留原命令、WHPX host、单窗 win32-vulkan、VirGL、Venus、Venera、libusb、VirtIO、UEFI、DirectSound、监控和现有工具、图标与包结构，不恢复已裁剪后端。

限时一次 Windows 验收，核对 Venera 加载、无重复 0x10c/0x1200、原生窗口实际键鼠、登录桌面刷新、D3D11/12 和 Vulkan 硬件绘制读回与正常关机。复用 M8 或更新镜像一次启动，核对 WHPX、Niri、VirGL、Venus、动态实屏与关机。若宿主截图失败，补充授权仅再启动一次 M8 补测动态实屏。检查 usb-host、无 SDL、变更 DLL 及 Scoop 隔离安装启动。验收预算约 15 分钟，编译、下载和必要定位另计，长测和优化延后。通过后提交推送、核对远端、发布 11.2.0.3 或下一空闲版本 Windows x86_64 包及 SHA-256，更新 dev/qemu，保留历史及全局安装。核心故障未修复不发布。

## 25. V2.10 — 原生 Win32 Vulkan 显示与输入

沿用第 24 节单实例、原盘授权、认证与安全边界、WHPX host、11.2.0.3 架构、GPU 修复和发布结构。先对照固定版 QEMU SDL2、Input Core、DisplayChangeListener 和 SDL Windows 源码，再隔离开发。单 HWND、无 SDL。窗口线程管理 Win32 状态，主循环同步 QEMU 输入、光标、运行状态和 UI 尺寸。

相对模式点击捕获、Raw Input 移动、Ctrl+Alt 释放，绝对模式按实际图像映射。支持动态切换、五键、双轴滚轮、拖动、客体光标形状位置与热点，避免双指针。按扫描码处理左右修饰、扩展键、特殊键、重复与组合，支持发送 Ctrl+Alt+Delete、Alt+Enter 全屏和关闭请求关机。失焦、暂停、最小化、溢出和退出安全释放。Per-Monitor V2，物理客户区、交换链、黑边和指针共用变换，处理变 DPI、最大化、恢复与重建，通过 QemuUIInfo 通知。

CS64 175% 先用原配置启动登录，核对 Venera、实际键鼠、目标探针、光标反馈、焦点、缩放及全屏恢复、正常关机，记录宿主、图像、客体与命中坐标。其他 DPI 用确定性测试。独立调查 xHCI 与 Tablet、PCI 拓扑、WHPX、启动与 PnP 证据，解决后补验绝对模式，可据证延后独立故障。复用 M8 一次验收 Niri、键鼠、窗口、Vulkan 动态实屏与正常关机。集中验收约 15 分钟，编译下载与必要定位另计。长测、优化、多屏实测延后，多控制台、剪贴板、拖放仅登记差异。

检查 libusb、无 SDL、运行包和隔离 Scoop。主要功能及必要验收通过后提交推送并核对远端，按既有流程发布 11.2.0.4 或下一可用版本、源码与 SHA-256，更新 dev/qemu，不替换宿主全局安装。未通过不得更新正式清单。

补充授权：M8 旧动画探针在窗口放大后异常退出，允许仅再启动一次，使用独立临时探针验证动态分辨率变更前后的连续呈现，不重建 Buildroot 或更改原镜像。通过后继续发布。

## 26. V2.11 — 纯文本剪贴板和无缝鼠标

沿用第 24、25 节 CS64 原盘授权、单实例、认证、安全、单窗 Vulkan、WHPX、Venera、VirGL、Venus、libusb 与发布约定。以 11.2.0.4 为基线，兼容 2025.cfg 原命令，允许直接修改该配置、system.qcow2 和必要客体驱动，不变更 GPU、磁盘、默认 PS/2 或全局安装。四线隔离开发，由主 Agent 统一操作桌面与虚拟机。

- A 每台虚拟机显式选择共享，默认关闭。Win32 CF_UNICODETEXT、监听与序列号通过 QEMU Clipboard Peer、qemu-vdagent（mouse=off）、VirtIO Serial com.redhat.spice.0 传输 UTF-8 纯文本。兼容中英文、Emoji、多行与换行，处理占用有限重试、所有权、空值、重复、重连与退出，异步隔离窗口及主循环。不记录内容。允许 spice-protocol 构建头，不新增 SDL、GTK、GLib、SPICE Server 或 Viewer 依赖。QEMU 核心沿用 11.2.0.4 已有的 GLib。
- B 核实 Windows Server 2025 驱动与官方 Agent 独立运行条件，必要时最小 Rust 客户端。仅交互用户普通权限和指定串口，不跨会话、安全桌面或监听网络。独立交付安装与启动方法。
- C Buildroot M8 复用 7945HX 工具链独立构建 Rust 客户端，声明式集成，仅启用共享的 QEMU 会话以普通用户访问指定端口。Niri 原生 Data Control 管理 MIME 和所有权，支持重启恢复。不新增 setuid、宽泛权限、X11、Cairo、Pango 或完整 spice-vdagent，不重建系统。
- D 窗口模式可切换无缝与传统捕获。以客体可靠位置及继续向外移动触发释放，防抖、可选前台重入捕获，缺少反馈时手动释放。保留 Ctrl+Alt、全屏无限移动、拖动、热点和焦点清理。绝对模式按实际图像自由进出，兼容 DPI、黑边和设备切换。

集中限时约 15 分钟，编译下载及必要定位另计。仅合成文本，验证两客体实际应用双向粘贴、Windows 登录与重连、Venera、175% DPI 命中、边缘释放及重入、手动释放、全屏恢复，M8 普通用户、Niri、鼠标和 Vulkan 动态画面，两者正常关机。检查依赖、包增量与隔离 Scoop。核心验收通过后提交推送核对，发布 11.2.0.5 或下一空闲版本、校验值及源码，更新 dev/qemu。未通过不正式发布。长测、异常断连压力、多屏、其他格式及优化延后。

## 27. V2.12 — 原生 Vulkan 动态分辨率与窗口自适应

以 QEMU 11.2.0.5（54641134f）、virglrenderer 9a317a2 和 Core 22a0e6c 为基线。沿用第 24 至 26 节的原盘授权、单实例、安全约束、发布流程、WHPX host、单窗、GPU、输入和剪贴板能力。兼容原启动命令与 seamless 等选项。统一按 VGA / CPU framebuffer 和 VirGL / Venus Blob（含 Venera、Niri）的实际可见区域处理尺寸，忽略纹理容量和分配填充。

- `-display win32-vulkan,resize=guest` 为默认。客体可见分辨率变化时，按当前显示器工作区、标题栏、边框及每窗口 DPI 调整普通窗口，客户区物理像素优先 1∶1，超限等比缩小，保留位置并按需移入工作区。合并重复或瞬态事件，手动调整保持到下次真实变化。最大化、最小化和全屏时延后至恢复。禁止向客体反馈窗口尺寸。
- `resize=host` 仅通过 QemuUIInfo 通知实际客户区尺寸。客体不支持或拒绝时保留等比缩放。`resize=fixed` 双向均不请求调整。三种模式共用交换链重建、黑边、绝对坐标、相对捕获与无缝释放、光标位置形状及热点。不得重复缩放或形成反馈循环。

复用编译缓存，不重建系统，不更改 Venera、Mesa、剪贴板客户端或增加服务。仅直接阻塞时考虑修改 renderer。主 Agent 独占操作窗口及虚拟机。集中验收约 10–15 分钟，编译、下载和必要故障定位另计。CS64 175% 使用 2025-clipboard.cfg 和原盘一次启动，核对至少三种实际分辨率与客户区、点击、最大化、全屏、恢复、无缝鼠标和双向剪贴板。M8 或更新镜像一次启动，验证 Niri 改分辨率及窗口自适应、键鼠与动态 Vulkan 呈现。两客体正常关机。超限可用确定性测试，Host、Fixed 验证方向与去重，区分通知与驱动实际响应。

核心验收通过后推送并核对 QEMU 和 Core，发布 11.2.0.6 或下一空闲版本、源码及 SHA-256，更新 dev/qemu 并隔离验证 Scoop 安装。保留全局安装。长测、多屏实测及优化延后。

## 28. V2.12.1 — Win32 Vulkan 首次鼠标捕获

以 QEMU 11.2.0.6（09bd07bb3）、Core 2678672 和 virglrenderer 9a317a2 为基线。仅修复相对鼠标捕获时的光标漂移。首击仅捕获，区分宿主捕获点与客体实际热点，不用未经验证的相对位移对齐。旧位置、过期输入与宿主定位产生的移动不得触发客体移动或越界释放。仅凭本次捕获的有效客体位置反馈和后续向外移动无缝释放。保留自动重入、Ctrl+Alt 手动释放、默认 PS/2、DPI 与光标同步、三种窗口模式、全屏恢复、剪贴板和 GPU 功能。不改 renderer 或客体客户端，不增加运行时依赖。

沿用第 24 至 27 节原盘、单实例、安全及发布约定。CS64 在 175% DPI 下使用 2025-clipboard.cfg 和 system.qcow2，复用输入探针，集中验收启动登录、首次捕获、释放与重入、点击命中、一次客体分辨率调整、双向文本剪贴板与正常关机。约五分钟，编译及必要定位另计。通过后推送并核对 QEMU 和 Core，发布 11.2.0.7 或下一空闲版及 SHA-256，更新 dev/qemu 并隔离验证安装，保留全局版本。

## 29. V2.12.2 — USB Tablet 桌面输入与 PS/2 兼容

以 QEMU 11.2.0.7（b4cbc5023）、Core f0fd4a6 和 virglrenderer 9a317a2 为基线。先在 CS64 的 2025-clipboard.cfg 显式追加 qemu-xhci 和 xhci.0 上的 usb-tablet，使用 Windows 自带驱动。保留 2025.cfg 和旧机型的设备默认值与 PCI 拓扑。沿用第 24 至 28 节的原盘、单实例、认证、WHPX、Venera 与安全约定。

绝对模式按实际图像区域和物理像素映射，进入即定位，首击直接送达，随后移动连续。黑边和画面外恢复宿主操作，拖动仅在按键期间临时捕获。禁止相对补偿、固定光标或普通移动时重定位宿主光标。窗口状态和客体尺寸变化后保持坐标、单一光标形状与热点同步。PS/2 保留 Raw Input、Ctrl+Alt 释放、连续相对移动与运行时设备切换，允许传统捕获。旧反馈不得导致错误定位或额外输入。

复用输入探针，在 175% DPI 下从宿主实际操作，验证首击与紧接的移动、中央和四边反复进出及命中、分辨率变化、最大化、全屏与恢复、文本往返和正常关机。短验 PS/2。仅改动共享输入逻辑时按需复用 M8 冒烟。集中验收约 5–10 分钟，不含编译和故障定位。若 .7 仅需配置即通过，固化配置和文档。如果需要修复源码，验收通过后推送并核对相关仓库，发布 11.2.0.8 或下一空闲版、源码和 SHA-256，更新 dev/qemu 并隔离验证 Scoop，保留全局安装。

## 30. M5–M7 — Windows 11 Minimal 独立镜像实验

仅本实验允许构建 ISO 与自动安装，不改变 Server Core 默认值。M5 已完成原版 ISO，保留作体积对照，不重建。M6 直接交付经实际安装验收、可供真机测试的 Windows 11 Minimal ISO，以 Windows Server 2025 Desktop Experience 为参照。

在 CS64 物理机独立目录运行 UUP Converter，复用 M5 已校验的 UUP、源码和配置，不重复下载完整输入，不修改宿主全局安全配置。30 分钟为效率参考，不设硬超时。QEMU 仅用于安装及功能验收，禁止客体构建。避免额外虚拟机、SSH、差分盘和传输。M6 沿用 Taskfile，优先配置，必要时最小修改源码，失败时复用有效中间产物。源码、组件和依赖分析随实现进行，不独立分期，不重写 Converter 或引入通用分析引擎。

构建时优先不集成或离线移除 Store 客户端及消费应用、Copilot、Recall、非必要 AI 应用、Widgets、OneDrive、Phone Link、Xbox、Game Bar、Teams、Outlook、Microsoft 365 Hub、新闻、天气和游戏。Defender Antivirus 完整移除仅验证受支持的离线维护路径，无法确认安全移除及更新兼容时保留并记录，不绕过保护或关闭防护，不阻塞首版。

保留签名和正常维护路径、Windows Hello、Passkey 及第三方 Provider、TPM、凭据保护、防火墙、证书、WinGet、Appx/MSIX、Windows Update、DISM、SFC、WinRE、WHPX、Hyper-V、QEMU、OpenSSH、ssh-agent、RDP、PowerShell、Scoop 和开发工具兼容性。保留 D3D12、Vulkan、GPU 加速、消费级驱动与 PnP、无线网络、蓝牙、音频、触控板及笔记本熄屏、睡眠、休眠和唤醒。

使用成品 ISO 在空白 QEMU 虚拟机中 UEFI 启动、完整安装、进入桌面、重启及正常关机。核对实际移除项、验证保留能力并检查组件完整性。区分未集成、卸载、功能禁用与残留，区分功能实测和可用性检查。无法在虚拟机验证的硬件功能标记待真机验收。静态检查不能替代安装验收。

交付 ISO、可重建的 Converter 源码修改及配置、实际移除清单、QEMU 验收报告、与 M5 的 ISO 体积对比、构建耗时、未解决问题和限制。

### M7 — UUP Converter 源码级重构与最小化 Windows 构建

以 Server 2025 Desktop Experience 实际组件集为参照，从组装阶段最小化 Windows 11。M6 的源码修改限制仅适用于 M6。用 gh fork 实际提供 Windows convert-UUP.cmd 的上游，排除 Linux/macOS Converter。无对应 GitHub 上游时独立建库导入校验过的原版，固定版本，保留原始源码与完整历史。允许重构、拆分、重写 Batch 和变更配置接口。Core 编排与验收，Converter 负责镜像构建。

完整阅读 Windows Converter 源码，结合实现厘清 UUP 分类和依赖、ESD/CAB/WIM 转换组装、Edition 生成、CBS/DISM 组件存储维护、累积更新、组件和应用集成、安装、恢复与启动镜像生成。按配置选择组件并管理依赖，优先避免引入，其次离线维护。比较系统包、Optional Features、FoD、消费组件、AI、Xbox 和游戏、OneDrive、Store、应用和运行时、服务与计划任务。禁止以 Debloat 开关、应用白名单或安装后清理为主要方案。

沿用上述保留能力，确保 Win32、DWM、Explorer 和基本桌面。单列安全、启动、更新维护与必要驱动基础设施，禁止牺牲功能换取指标。CS64 物理机复用 M5/M6 输入和工具，不重建原版，不改宿主全局配置。先增量实验，减少完整构建和中间产物。QEMU 仅用于安装及运行验收。

按相同条件比较 M6、M7，尽可能复用现有 Server 2025 作第三组。记录 ISO、install.wim 大小、安装后磁盘占用、系统包和功能数量、后台进程、运行服务、计划任务数量、空闲内存和 CPU 占用、启动时间。沿用上述 QEMU 安装、桌面、重启、关机、组件维护及关键功能验收，单列真机项。

交付 Converter fork、上游差异、组件配置、可安装 ISO 与 SHA-256、对照结果、移除与保留清单和未解决依赖。须证明组装逻辑实质改变并实测系统组件或运行资源减少。仅有分析、生成 ISO、通过 SFC、进入桌面或减少应用均不足以验收。

#### 白名单加法式组装

先以缓存原包、源码和实验核对粒度、基础 ESD 内容、CAB/ESD 与组件映射、Edition、语言、功能、累积更新和依赖，区分必需项、独立选择项与固化项。优先从最小可启动系统按用途白名单自动闭包依赖，未选择且非依赖项不集成。其次采用最小基础镜像加独立包。仅实验证明无法独立组装后，才可对固化的非必要项离线精简，分别记录 UUP、CBS、基础镜像或 Converter 的限制。保留安全、维护和启动设施。研究与源码改造、实际构建和安装验收同属 M7，不独立分期。
