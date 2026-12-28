# core

M1 在 CS64 上从官方 WIM 离线构建 Windows Server 2025 Standard Server Core。输入路径见 `scripts/common.ps1`。默认使用 Scoop QEMU 11.2.0 的 x86_64 模拟器、qemu-img 和 EDK2，固定 `-cpu host -accel whpx`，不回退至 TCG。使用 PowerShell 7 和 Task，SSH agent 须提供唯一的登录密钥。

## 操作

在项目根目录的 PowerShell 中依次执行 `task doctor` 和 `task build`，两项任务会通过 RunAs 请求管理员权限。构建从只读 ISO 查询版本，创建独立的 64 GiB 动态 VHDX，部署 WIM，注入 viostor 和 NetKVM，配置 SSH，生成 UEFI 回退引导并转换为只读 QCOW2。无需在客体挂载安装介质。构建前先停止已有项目虚拟机，串行执行任务。

使用普通权限执行 `task test`。每次测试使用全新差分盘，依次验证首次配置原地重启、连续五次 SSH 正常重启、两次冷启动、组件依赖与服务状态、DISM、UTF-8 脚本、SSH 交互和正常关机。测试后虚拟机保持关闭。

- `task clone` 新建并选中差分盘，保留旧盘。
- `task boot` 以标准 VGA 无窗口启动当前差分盘，首次使用自动创建。`task boot -- -Winq` 显式选择相邻 buildroot 的 `dist/m23/host/bin/bin`，仅为 M2 保留。
- `task ssh` 通过 127.0.0.1 的 2201 端口登录 Administrator，直接进入 Nushell。可执行 `nu script.nu`、`powershell.exe -NoProfile` 或 `cmd.exe`。
- `task audit` 在运行中的客体采集组件和资源数据。
- `task stop` 通过 SSH 请求正常关机并等待 QEMU 退出。
- `task clean` 清理已卸载的构建中间盘，保留基础镜像、差分盘和报告。

`dist/current` 指向当前构建编号，`dist/build-<编号>/build.json` 记录来源、校验值、版本和耗时。该目录的 `active` 指向差分盘子目录，其中保存 `test.json`、`audit.json`、`inventory.json` 和 QEMU 日志。SSH 主机密钥首次连接时按差分盘单独信任。基础盘与中间盘含随机生成的初始口令，应将整个 dist 视作敏感数据，仅限本机使用。

## 验收口径

同一个 QEMU 进程完成首次配置重启和五次 SSH 重启。QMP 仅在测试时监听 127.0.0.1 的 44201 端口以核对 RESET 事件。每轮检查进程 PID 和创建时间、客体启动时间、正常关机事件、Administrator 密钥登录、DHCP、viostor 和 NetKVM 的 PnP 状态。两次冷启动各启动新进程。

启动耗时截至首次成功执行 hostname，包含 SSH 轮询。重启耗时含 3 秒关机延时。第二次冷启动通过探针后静置 30 秒，再每秒采集一次 CPU，共五次。服务、进程和内存是审计时的快照，含审计开销。Feature 统计已启用的 DISM OptionalFeature，驱动包包含系统内置项。

SSH 仅允许管理员密钥登录，防火墙规则限定 QEMU 用户网络网关 10.0.2.2。首次配置日志位于客体 `C:\Core\init.log`。

## M1 配置

`config/m1.json` 固定精简清单和 [Nushell 0.118.0 发布包](https://github.com/nushell/nushell/releases/tag/0.118.0) 的 SHA-256。首次构建需下载 Windows x64 MSVC ZIP，离线重建可复用 `dist/nu-0.118.0-x86_64-pc-windows-msvc.zip`，每次均校验。仅部署 nu.exe 和许可证。在目标 SYSTEM hive 追加客体 PATH，保留原有可展开变量。在 SOFTWARE hive 将 OpenSSH 默认 Shell 设为 `C:\Core\nu.exe`。新用户继承 UTF-8 配置，管理命令仍可调用 Windows PowerShell 和 cmd。

- 以 M0 的角色、包、服务依赖和启动清单为依据。PowerShell 依赖 .NET Framework 4.x，保留两者及 WinRM、WMI、存储管理、更新、Defender、防火墙、WOW64、字体、DirectX 和完整基础驱动。
- DISM 先移除 WCF TCP 端口共享，再移除 WCF 服务、系统数据归档和 SMB Direct。移除英语语音识别、语音合成、记事本及 WMIC，保留语言基础包、WMI/CIM 和 Windows 脚本兼容能力。恢复已移除的功能可能需要匹配版本的组件源。
- 在离线 SYSTEM hive 禁用 LanmanServer、RemoteRegistry、SysMain、DiagTrack 和 UALSVC。M0 的服务依赖表显示这五项均无 SCM 反向依赖。此镜像不提供 SMB 共享、远程注册表或用户访问日志，不适合依赖这些能力的服务器角色。
- 计划任务在离线构建中声明，首次启动调用任务计划程序 API 禁用 CEIP Consolidator、PI Sqm-Tasks 和两项用户头像更新。保留设备安装、证书、更新、组件维护、存储检查和安全任务。客体审计记录软件包状态、角色依赖、服务启动模式及正反向依赖、计划任务、启动命令和后台进程。
- `task compare -- <M0构建编号>` 对比两个构建的已验收差分盘，写入当前构建的 `comparison.json`。M0 基线代码在提交 `5b69991`。保留原始报告，比较前请勿用新差分盘覆盖 active 选择。

## M0 基线

2026-12-28，CS64，Windows Server 2025 Standard Server Core 10.0.26100.34034 x64 en-US，索引 1。Scoop QEMU 11.2.0，8 vCPU、8 GiB、q35、标准 VGA、VirtIO Block 和 Network。构建编号 cfea26dd4ce34c559620dfc6117135ce。

构建 111.72 秒（部署 74.70 秒，转换 5.10 秒）。首次 SSH 106.68 秒，五次原地重启平均 13.68 秒，冷启动 6.31 和 6.29 秒。QCOW2 长度 8,342,339,584 B，构建时分配 8,066,367,488 B，系统分区已用 10,790,436,864 B。客体已用 / 空闲内存 1,195,868 / 7,186,156 KiB，空闲 CPU 平均 6.4%。69 个进程、46 个运行服务、24 个启用 Feature、12 个已安装 Capability、367 个驱动包。

## M1 回归结果

CS64，构建 311062a72a0c41b4bc2f96d84a6cc89a，验收差分盘 55106a45477140038b40aedee78d8f38。基础系统、ISO、驱动和虚拟硬件与 M0 相同。构建时间包含本地缓存的 Nushell 发布包校验，未计首次下载。

| 指标 | M0 | M1 |
| --- | ---: | ---: |
| 构建时间（秒） | 111.72 | 133.67 |
| 基础盘验收后实际分配（MiB） | 7955.88 | 7842.13 |
| Windows 分区已用（MiB） | 10290.56 | 10061.25 |
| 已用内存（MiB） | 1167.84 | 1154.04 |
| 空闲内存（MiB） | 7017.73 | 7031.53 |
| 空闲 CPU 平均值 | 6.4% | 2.8% |
| 首次启动至 SSH（秒） | 106.68 | 100.65 |
| 五次原地重启平均（秒） | 13.68 | 12.04 |
| 两次冷启动平均（秒） | 6.30 | 9.54 |
| 进程 / 运行服务 | 69 / 46 | 66 / 44 |
| 自动启动服务 / 启用任务 | 42 / 70 | 37 / 66 |
| Feature / Capability / 驱动包 | 24 / 12 / 367 | 20 / 8 / 367 |
| DISM 包清单条数 | 79 | 61 |

M1 系统分区少用 229.31 MiB，验收后基础盘少用 113.75 MiB。转换结束时的分配量记录在 build.json，可能与验收后不同。最终分配量由 qemu-img 和 Windows GetCompressedFileSizeW 交叉核对。M1 两次冷启动分别为 9.46 和 9.62 秒，平均比 M0 慢 3.24 秒。时间和资源为本轮样本，受后台维护和主机负载影响，不能据此断定长期性能变化。

PID 30548 内完成首次配置重启和连续五次正常重启，每轮 SSH、公钥、DHCP 和两个 VirtIO 设备检查通过。两次冷启动通过。真实 SSH PTY 确认 Nushell 0.118.0 交互模式、代码页 65001 和表达式求值。nu 脚本验证 UTF-8 文件往返、结构化数据和循环。DISM CheckHealth 未报告损坏，NetFx4 查询、PowerShell、cmd、服务及 NTFS 检查通过。图形验证限于基础文件保留，未执行 M2 GPU 测试。

## M2.0 — Windows x64 QEMU

在 CS64 上使用 Git Bash、PowerShell 7、Task、uv 和相邻 Buildroot 已验收的 M2.3 缓存。从 Core 根目录执行，所有新文件写入 `dist/m20`，不需要更新 Scoop 或 Buildroot。以下顺序先测官方版，再测集成版。每次运行保留独立测试盘和报告，官方版使用回环端口 22202 和 44202，集成版使用 2201 和 44201。请与日常 Core VM 串行使用。

```powershell
task qemu:build
task qemu:test-windows
task qemu:build BACKEND=winq
task qemu:test-linux
task qemu:test-windows BACKEND=winq
```

- 官方 [v11.2.0](https://gitlab.com/qemu-project/qemu/-/commit/88504569ca0b866453260fbc01f7990bbbf40b47) 对应 `88504569ca0b866453260fbc01f7990bbbf40b47`。Scoop 自报 `v11.2.0-12142-g6a538989ad`，仅作既有运行对照。
- [WINQ-EMU](https://github.com/cmspam/winq-emu-qemu/commit/596dd7dd79870ff9eedc260cc7c800243da0ee16) 与官方 v11.0.0 的共同基点为 `98b060da3a4f92b2a994ead5b16a87e783baf77c`。60 个文件有差异。提取 SDL 的 EGL 可用性判断和鼠标模式切换逻辑，使用原子标志在事件线程处理 SDL 调用。保留官方 11.2 的 WHPX、CPU、SDL swap interval、VirtIO GPU、VirGL 和 Venus 实现。排除旧 WHPX 的 MSR、PAT、退出循环及嵌套虚拟化修改，排除 9p、视频解码、EDID、定时调优、未使用的 win32-gl 后端及诊断代码。
- Windows 共享句柄、内存类型、跨设备资源导入、线性图像 PBO 和 fence 锁修复由 [renderer f6b2373b275eb7554d5ede1b898df338920066b3](https://github.com/dsoyet/winq-emu-virglrenderer/commit/f6b2373b275eb7554d5ede1b898df338920066b3) 提供。复用 `../buildroot/dist/m23/host/bin/bin/libvirglrenderer-1.dll`，SHA-256 为 `D5C4C48FB4EAED34BE421C9E1237DE8F27C426284FA52F08E898E122286E8F88`。M2.3 的 [67fc0008](https://github.com/dsoyet/winq-emu-qemu/commit/67fc0008da2d6d8816f8cf347456423d42dc98bc) 尝试从共享 PBO 上传 Windows blob scanout，源缓冲仍黑，未纳入。
- `scripts/qemu.ps1` 校验相邻项目的 `m23.sha256`、56 个 UCRT64 包和 renderer，复用 `dist/m23` 的归档、keycodemapdb、vr、头文件及导入库。GCC 16.2.0、binutils 2.47、Python 3.14.11、Meson 1.13.1、Ninja 1.13.2、GLib 2.90.3、slirp 4.9.9、pixman 0.46.4、epoxy 1.5.10、SDL2-compat 2.32.76、SDL3 3.4.22、virglrenderer 1.3.0。完整参数见 `scripts/qemu.sh`。首次配置需要获取 QEMU Python 构建依赖。两版均禁用 TCG。
- Windows 报告在 `base` 或 `winq` 下的 `build-<编号>/<差分盘>/test.json`。Linux 复制相邻 Buildroot 的 `dist/m23/m2`、`dist/m23/native`、`dist/m3` 导出和测试脚本到 `linux-*/`，核对镜像审计，使用快照、动态回环 QMP 端口和独立进程。需要可见的交互式桌面，避免遮挡 SDL 窗口。每组保留 `gpu.json`、串口和像素样本，M2.2 的 `gpu.trace` 和 `sync.json` 用于核对资源释放和 fence。

构建自动生成 `dist/m20/base.zip` 和 `dist/m20/winq.zip`。解压后保留 EXE、DLL 与 `share` 的相对位置，`runtime.json` 列出程序与逐个 DLL 的 SHA-256。仅交付 x86_64 模拟器，Core 继续使用 Scoop 的 qemu-img 和 EDK2。Buildroot 可独立解压到新目录，指向其中的 `qemu-system-x86_64.exe`，保留现用版本用于对照。Linux 图形参数为 `-accel whpx -cpu host -machine q35 -vga none -device virtio-vga-gl,blob=on,hostmem=1G,venus=on -display sdl,gl=on`。

### Venera 专项初测

两类回归通过后可执行 `task qemu:test-venera`。仅限已关机的集成版验收盘。使用新的 `dist/m20/venera-*/venera.qcow2`，以原验收盘为只读后备，SSH 回环端口 22201，沿用该盘主机密钥。输入为 `../venera/venera-setup-0.2.5.193.c71bd5d.exe`、Buildroot M2.3 的 d3d-m23.exe 和 draw-m23.exe，以及 UCRT64 包中的应用本地 Vulkan loader。仅在此实验客体中通过客体 `bcdedit /set "{current}" testsigning on` 启用测试签名（安装器的自动启用步骤依赖 Server Core 未提供的 manage-bde.exe），重启后静默安装，再重启检查 VioGpu3D、SSH、Vulkan 枚举和离屏读回。保留实验盘和本地报告，不把测试签名写入正式镜像。

### M2.0 验收记录

[winq-11.2](https://github.com/dsoyet/winq-emu-qemu/tree/winq-11.2) 固定在 [6da210f0bc4863e38c8e52d7c1bb2a373e7eace9](https://github.com/dsoyet/winq-emu-qemu/commit/6da210f0bc4863e38c8e52d7c1bb2a373e7eace9)。SDL 修改为 47ea1d449。WGL 下销毁上下文可能丢弃未返回的 ring fence，首次追踪为 374 个请求、372 个响应。6da210f0b 将无 fence 的销毁命令留在原队列，等该上下文的 ring fence 由既有轮询机制完成后重试。

CS64，M1 构建 311062a72a0c41b4bc2f96d84a6cc89a。两版均完成首次初始化原地重启和五次 SSH 原地重启，六次 RESET 的 PID 与进程创建时间不变。SSH 密钥、VirtIO Block/Network、两次冷启动及正常关机通过。日志见中断向量 0 警告，未见 WHPX VP exit 4 或指令解码异常。

| 构建 | PID | 首次 SSH（秒） | 五次重启至 SSH（秒） | 冷启动（秒） |
| --- | ---: | ---: | --- | --- |
| 官方源码 | 4396 | 111.94 | 12.84、11.91、12.15、11.82、11.98 | 6.42、6.38 |
| 集成版 | 15576 | 108.54 | 12.50、12.34、12.33、12.38、12.03 | 9.52、9.41 |

本次交付的 qemu-system-x86_64.exe SHA-256（重新链接可能改变 PE 时间戳）。

- 官方 `CD9D629D0F7820190FB3F94F9EA3CC58C3EDCA15E8FA6995F1F151F9470C139F`
- 集成 `D0A1309376890E130261B7B8FE989D9C9B5BA4332A1280E90465634685FA9F98`

Linux 在 `dist/m20/linux-g_l_hu1q` 通过三组验收。VirGL 和 Venus 对应 RTX 4080 Laptop 宿主 3D 活动。Intel 和 NVIDIA 分别绘制并读回中心 ff0000ff、角落 ffff0000。并发 EGL/Vulkan、默认 DMA-BUF、Niri 滚动换列、窗口关闭重建均通过。10 帧检测到 5 次方向变化，重建后像素正确。379 个 fence 请求与响应 ID 全部匹配，在途归零，记录 52 次资源取消引用、40 条 blob 取消映射事件和 9 次上下文销毁。Zed 选择 NVIDIA Venus Vulkan，原生 Wayland 首帧、编辑、保存和重新打开通过。另一次启动 `linux-skm3f5qs` 在 /sbin/init 后等待登录超时，原因未定，相同程序和参数的新实例通过。

Venera 实验盘 `dist/m20/venera-c863fc43aa7841afa68f78c1dea6c181` 保留 test.json、setup.log 和 QEMU 日志。PID 26184 内两次重启，SSH 恢复，末次探针后 hostname 返回 CORE-M1，无卡死。VioGpu3D 加载，PnP 错误码 0。应用本地 Vulkan loader 1.4.370.0，vkEnumeratePhysicalDevices 返回 -3。D3D11 和 D3D12 识别到 1af4:1050，创建设备均返回 0x887A0004。离屏绘制与读回未执行，未判断 WDDM 呈现或黑屏状态。

## V0 — Validation OS 硬盘实验

仅在 CS64 本机用于开发、驱动验证和兼容性研究。不要分发镜像。默认任务仍使用 M1。要求现有 M2.0 的官方和集成二进制、ucrt64 GCC/objdump、M1 的 Nu ZIP 和唯一的 SSH agent 密钥。使用 PowerShell 7，按顺序执行。

```powershell
task v0:build
task v0:test
task v0:winq
task v0:control CONTROL=M0
task v0:control CONTROL=M1
task v0:compare
```

- 构建经 RunAs 使用隔离目录。目录编号见 `dist/v0/current`。ISO SHA-256 固定在 `config/validation-os/profile.json`，来自本机首检，未取得独立发布校验值。校验版本 10.0.26100.10068、AMD64、en-US。2026.11 根据所提供文件名和时间标识。索引 1 为 ValidationOS_Install，索引 2 为 ValidationOS_Boot，GenImage 的 USB 参数才选择后者。
- `v0.pkg` 仅选择 Microsoft-WinVOS-Apps-Package。零 CAB 试验已能启动、联网和运行 nu.exe，但 Nu 报 config_dir_not_found，且缺少 chcp。单选 Apps 后两项恢复。GenImage 自动带入 WOW64 和 en-US 配套 CAB。未选择完整 apps.pkg、NetFx45、PowerShell、Graphics 或 InboxDrivers。未禁用服务或改分页策略。沿用 virtio-win 的 2k25/amd64 viostor 和 NetKVM。启动后两者绑定 PCI 1AF4:1001 和 1AF4:1000。
- `task v0:boot` 启动当前差分盘，`task v0:ssh`、`task v0:audit`、`task v0:stop` 分别登录、审计和关机。另建日常盘用 `task v0:clone`，会切换 active，先完成验收和对照。V0 SSH 仅绑定 127.0.0.1:2202，测试 QMP 用 44203。对照盘位于 controls，使用 22203 和 44204。集成版使用独立 winq 子目录，与官方版串行，共用 2202。每盘首次连接独立信任公钥。
- 客体内置 sshd 自动生成主机密钥，仅允许 Administrator 公钥。防火墙公共配置开启，默认阻止入站，仅添加来自 QEMU 网关 10.0.2.2 的 TCP 22 规则。观察到系统自行进入 Administrator 会话 1，Winlogon 以 SYSTEM 运行，未查询到 AutoAdminLogon 值。GenImage StartupCommand 使用 cmd /k 启动 start.cmd。SSH 会话 0 直接运行 Nu。验收基础功能通过后在差分盘写入 C:\Core\local-nu，后续本地进入 Nu，exit 返回 cmd。无 DWM 进程或 System32\dwm.exe。通过 SCM 查询服务，通过 shutdown.exe /r 或 /s 正常重启或关机。
- 结果位于 `dist/v0/build-<编号>`。build.json 记录部署，catalog.json 列出 ISO 两个索引、238 个 CAB、35 个 PKG、直接包含关系、工具及按名称归类的标签。安全相关项包括 SecureStartup、Privacy、SmartCardSupport 和 LockMemoryPrivilege，未主动添加。子目录保存 test.json、audit.json、sample.json。官方通过后才执行集成版启动、SSH、PTY、单轮功能和独立密钥检查。
- ISO 的 Image Builder CLI 提示缺少 .NET 宿主，正式 APIValidator 需要 WDK。未安装两者。apisurface.xml 合并 SDK 的 WinVOS_DDIs 和 Apps_DDIs，按模块和符号去重，未使用全功能合集。api.json 用 objdump 对照 Nu 的 391 个命名导入，385 个直接匹配。未匹配的是 ProcessPrng、SystemFunction036、CoCreateFreeThreadedMarshaler、CoTaskMemFree、NtCreateNamedPipeFile、NtCancelIoFileEx。这些差异不等于加载失败。SDK 列出 CreateFileW、CreateProcessW、CreateThread、WSAStartup、OpenSCManagerW 和 GetConsoleCP。运行证据包括 UTF-8 文件往返、结构化数据与循环、真实 PTY、HTTPS、服务枚举及原生进程快照。未验证所有 API 或任意应用。
- 离线 DISM 加包、驱动注入与枚举成功。宿主 Get-WindowsPackage 曾报 0x80040154，改用 dism.exe。客体 TrustedInstaller 存在但采样时停止，未找到 wuauserv、WinDefend、dism.exe、pnputil.exe 或 powershell.exe。不能据此保证在线更新或安全维护能力。建议从受信任的新 ISO 重建。未验证连续长时间运行、运行时限、在线修补或图形栈。当前仅具备继续做驱动实验的启动和管理条件。

### V0 实测对照

2026-12-29，CS64。两次从原始 ISO 组装的构建 773e166e5695472cb7765e18014901ce 和 16874128edb34065a04162028dfd3dab 均通过官方回归及集成启动，构建耗时 106.38 和 105.64 秒，Nu 哈希及 6 个包一致。后一次官方差分盘 f56f77fdc658469fa1597d2b510ad9fa，PID 40780、进程创建时刻 639341162673247777 ticks 不变，QMP 观察到五次客体 RESET，Winlogon 启动时间逐次变化，随后两次冷启动 PID 31444、20140。文件、HKCU、Nu 配置标记和 ED25519 主机公钥哈希均保留。集成版 PID 31204 首次 SSH 9.41 秒，主机密钥独立，正常关机。日志有中断向量 0 警告。

下表取后一次 V0 及两张 Server Core 基线的全新差分盘，详见 `dist/v0/comparison.json`。统一使用 M2.0 官方版、q35、WHPX host、8 vCPU、8 GiB、VirtIO 和标准 VGA。冷启动取两次平均，重启取五次平均，含 3 秒关机延时。第二次冷启动后传入相同原生探针，静置 30 秒，以 GetSystemTimes 取 5 秒区间，内存、服务和进程含探针开销。文件统计 C:\Windows 下的路径，跳过重解析点，硬链接按路径计数。不同 VM 的运行时段有重叠，单轮数据受宿主负载和 SSH 轮询影响。

| 指标 | M0 | M1 | V0 |
| --- | ---: | ---: | ---: |
| 原始 WIM 整个文件 B | 7801615001 | 7801615001 | 252646168 |
| 定制单索引 WIM B | — | — | 274222155 |
| GenImage 秒 | — | — | 56.03 |
| DISM 部署秒 | 74.70 | 61.19 | 6.84 |
| 转换秒 | 5.10 | 4.50 | 2.13 |
| 构建总秒 | 111.72 | 133.67 | 105.64 |
| 首次 SSH 秒 | 91.30 | 107.79 | 9.65 |
| 冷启动秒 | 9.43 | 9.47 | 4.26 |
| 原地重启秒 | 11.90 | 12.07 | 10.71 |
| 基础 QCOW2 分配 MiB | 7955.88 | 7842.13 | 858.88 |
| 系统分区已用 GiB | 10.07 | 9.81 | 9.17 |
| 可用内存 MiB | 7120.62 | 7175.09 | 7752.29 |
| 空闲时 CPU % | 0.78 | 1.05 | 0.04 |
| 文件 / DLL | 93630 / 16207 | 92474 / 15813 | 12091 / 2177 |
| DISM 包 / 驱动包 | 79 / 367 | 61 / 367 | 6 / 152 |
| 运行服务 / 进程 | 48 / 69 | 40 / 60 | 21 / 34 |

Server Core 沿用原构建计时与验收盘在线 DISM 清单，V0 使用离线 DISM 清单。Server Core 直接部署，没有定制 WIM。原始 WIM 含多个索引。QCOW2 采用验收后 qemu-img info 复测的 actual-size，构建结束瞬间的分配值偏低。V0 分区含 8 GiB pagefile.sys 和 256 MiB swapfile.sys，未扣减。相对 M1，基础盘少 89.0%，分区占用少 6.5%，可用内存多 577.2 MiB，构建耗时少 21.0%。这些数据不证明长期稳定性。
## Validation OS V1 实验

Server Core 仍是默认底座。V1 沿用 Validation OS 2026.11 (26100.10068)、Nu 0.118.0 和 V0 的 GenImage、DISM、VHDX、BCDBoot、QCOW2 流程。WHPX 使用 host CPU、8 vCPU、8 GiB。基础盘只读，运行数据留在 dist/v1。图形实验涉及测试签名和可见的 SDL 窗口，仅用于隔离的驱动开发环境。

### 复现

1. 执行 `task v1:build` 后用 `task v1:test` 验证 SSH、Nu、UTF-8、HTTPS、持久化、VirtIO、防火墙、五次原地重启、两次冷启动与关机。交互操作依次用 `task v1:boot`、`task v1:ssh`、`task v1:audit`、`task v1:stop`。通过回归后用 `task v1:compare` 输出 comparison.json。
2. `task v1:vga-control` 在 V0 子盘运行 Win32 对照。`task v1:test-window` 在 V1 新盘检查 WinSta0、Default 桌面、Win32 窗口、键鼠、退出、DXGI 枚举和 VGA 像素。
3. 初次用 `task v1:driver` 从已关机的 M2.0 Venera 实验盘以 snapshot 导出签名包。保留相邻 Buildroot 的 dist/m23 探针、着色器头文件和 external/probe/draw.c。依次运行 `task v1:test-gpu` 和 `task v1:test-present`，二者共用回环端口 2205，须串行。后者从前者的关机盘派生新盘。保持宿主桌面解锁，测试会将自己的 SDL 窗口置顶。采样点遮挡时丢弃该样本。GL 模式 QMP screendump 可能报 no surface，须结合 scanout.trace 与真实 SDL 像素判读。
4. 用 `task v1:build -- -Preset dx` 等选择 config/validation-os 下的 CAB 清单。diagnostic 单独写 dist/v1/diagnostic，其他配置更新 current。各 test 入口可附加 `-- -BuildId <32位构建ID>`。基础记录位于 dist/v1/build-*/ 下的 build.json、api.json 和运行目录内 test.json、audit.json。图形证据位于 dist/v1/{window,gpu,present}/build-*/运行ID。保留 backing 链。不要发布带有密钥或证书的本地产物。

核对了 WINQ-EMU 11.2.0 的 22 项运行文件、QEMU 6da210f0、virglrenderer f6b2373b 和 Venera v0.2.5 标签 c71bd5d，INF 为 11/29/2026,0.2.5.193。winq.zip SHA256 为 0816D40EF96B5C71E666278D8CCCB0445D9DAE2C1AF0CFE1A45514C67F52A162，Venera 安装程序为 BCBA564F832FD0557353305AF4D4578224DD0F731DFF56EBA30CD18EE7355607。未重编或覆盖共享运行时。

安装器退出 0xC0000139，导入检查发现 CryptUIWizDigitalSign 缺失。没有为此引入 NetFx45 或 BitLocker 管理工具。复用已核对载荷的 M2.0 测试签名目录包，校验 CAT 哈希和签名人指纹。在专用客体启用 Test Signing 并重启，仅导入签名公钥证书到客体 Root 和 TrustedPublisher，再用 pnputil 安装 INF 并重启。驱动、vgpusrv 和 ICD 的注册由此完成。尚未验证离线注入等价性。

### 基础盘回归

下表按构建 ID 前缀索引。容量单位为 MiB。源 WIM 252646168 字节。分区含默认 pagefile 8192 和 swapfile 256，也含运行时日志。CPU 为采样百分比，冷启动和重启为至 SSH 的平均秒数。V0 使用官方 QEMU，V1 使用 WINQ，部分回归并行运行，耗时差异不能单独归因于 CAB。

|配置|定制 WIM|QCOW2 分配|分区|可用内存|CPU|服务/进程|DLL|包/驱动|API|冷/重启|
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
|V0 16874128|261.52|858.88|9395.19|7752|0.04|21/34|2177|6/152|19835|4.26/10.71|
|v1 a5b7c838|268.47|876.94|9413.67|7754|0.08|21/34|2217|10/152|20060|4.27/10.85|
|V0 + Graphics 227ba9b9|318.82|1011.62|9565.75|7718|0.16|22/35|2425|10/159|21762|6.94/10.87|
|dx 493767bc|325.59|1029.56|9584.21|7720|0.12|22/35|2461|14/159|21987|9.26/10.84|
|theme 33046386|334.95|1053.00|9616.32|7692|0.15|24/36|2507|18/159|22110|4.44/10.86|
|monitor d0afcd6e|339.58|1069.00|11301.05|7601|1.09|25/36|2582|18/197|22354|6.92/11.21|
|diagnostic a37e7c29|365.35|1158.31|9715.09|7705|0.15|24/34|2781|46/251|23825|6.89/10.81|
|support e06e448a|345.07|1085.94|11324.58|7602|0.04|24/35|2630|22/220|22998|4.41/11.20|

### 组件与图形证据

- ISO 清单中，Apps 单 CAB 已有 D3D11/12、DXGI、d3dcompiler_47、d3d12core 和 dwmapi。未发现 dwm.exe 或 dcomp.dll。默认 v1 在此基础上加 PnP，提供 pnputil、安装 API 和 DeviceInstall。PnP 和 Graphics 各自带来中性、en-US、WOW64、WOW64 en-US 四项。标准 VGA 下会话 1 的 WinSta0\Default 窗口可接收键鼠并关闭，客户区和桌面 COLORREF 均为 60c020，QMP 有对应绿色块。Basic Render 仅用于枚举诊断。
- dx 再加 Graphics，带入 dcomp、dwmcore、dwm.exe 和 FontCache，Winlogon 与 DWM 位于会话 1。theme 再加 UXTheme 和 Themes。二者 VGA 客体能读回绿色，但宿主输出未通过。单独的 COM 包含 COM+，Fonts 包含 micross.ttf 等，GDIPlus 和 OpenGL 另有独立包。当前离屏路径未要求额外加入这些包。
- monitor 在 dx 上增加 Connectivity-Devices，引入 monitor.sys 和其他设备驱动。QEMU Monitor RHT1234 启动，DWM 反复在 DispBroker.dll+0x5B1DD 触发 C0000409，参数 7。support 再加 Driver-Support，仍复现同一异常。见 gpu/build-d0*/151*/dwm.wer 和 present/build-e06*/ad0*/dwm.wer。后者发现 44 份 WER 文件，分区占用受错误报告影响，另有 QEMU ctrl 0x10c error 0x1200。
- diagnostic 为 ISO graphics.pkg 连同 peripherals、usb 等递归展开的 13 个 CAB。含 TerminalServices（LSM、winsta、DispBroker.Desktop 和 RDP 相关文件），仅作诊断，没有开启或使用 RDP。观察到 LSM 运行以及重复 blob scanout。尚不能据此断定具体哪一个 CAB 必需。

### GPU 分层结果

1. **驱动与设备**。默认 v1 的 gpu/build-a5*/176f*/ 记录 VioGpu3D RUNNING、PCI 1af4:1050 started=1 problem=0、ICD 注册及非软件 DXGI 适配器。专用盘有 SSH、重启和冷启动记录。SSH 会话 0 的 Vulkan -3 和 D3D 0x887A0004 与 M2.0 症状相同，改由 start.cmd 在交互会话运行同一探针后成功。Server Core 的根因仍待独立复验。
2. **硬件离屏通过**。D3D11、D3D12 各一次，Vulkan 分别选择 NVIDIA 10de:27e0 和 Intel 8086:a788 各六次，三角形中心 ff0000ff，背景 ffff0000。上述目录的 engines.csv 和 engines-resampled.csv 对应 QEMU PID 29972，两个 3D 引擎峰值分别为 7.154% 和 0.946%。diagnostic 的 PID 40888 同次采集为 8.471% 和 0.609%。这些是测试期间活动，不能当作空闲占用。
3. **窗口提交部分通过**。无 DWM 的默认盘创建 DXGI 交换链返回 80004001，Vulkan 交换链返回 -3，Mesa 报无 DirectComposition。没有启用 GDI 回退。加入 Graphics 后普通与无边框窗口可以提交，dx 的 present/build-493*/104*/ 有交替读回和成功 Present，但 displayed 和帧统计为零，只有初始 scanout。theme、4 GiB hostmem、旧 WINQ 11.0 对照也未恢复动态画面。没有证据证明仅升级 11.2 导致故障。无 DWM 可以硬件离屏，窗口是否必须依赖 DWM 仍未确定。
4. **实际显示失败**。diagnostic 的 present/build-a37*/654*/ 中，D3D11/12 各两种模式每轮 60 帧，每轮 12 个红蓝读回样本正确，DXGI 统计 count 达 54，displayed 仍为 0。Vulkan Win32 WSI 普通窗口含 resize 重建共 50 次提交，全屏 25 次。各模式记录了键鼠与关闭。scanout.trace 有 371 次 SET_SCANOUT_BLOB 和 379 次 FLUSH。samples.txt 的 69 个无遮挡宿主样本中 66 个为 000000，3 个为 1d0c03，未出现预期动态红蓝图案。未证实 Independent Flip。
5. **宿主路径缺口**。6da210f0 的 hw/display/meson.build 只在 Linux 选择 virtio-gpu-udmabuf.c。Windows 的 virgl_cmd_set_scanout_blob 检查 fd 后调用 virtio_gpu_update_dmabuf，交付 EXE 中 0x1402ad2f4 调用 0x1402aa4f0，后者只有 xor eax,eax 和 ret。后续 virtio_gpu_update_scanout 只更新元数据。常规 SET_SCANOUT 的 GL 纹理绑定路径与此不同。命令 trace 位于参数检查之前，无法证明宿主导入了共享图像。需解决 Windows GPU 资源导入与同步，未做 CPU 拷贝替代。
6. **关机稳定性未通过**。未观察到 WHPX VP exit 4 或解码异常。部分呈现盘关机时 QEMU 发生 C0000005，present/build-493*/104*/fault.log 记录执行地址 0，栈顶返回地址 libvirglrenderer-1.dll+84600，对应 vrend_destroy_context 中经 epoxy_glBindTransformFeedback 的间接调用。尚未确认对象和上下文生命周期根因。保留原始二进制和故障盘。

默认配置是已实测硬件离屏的最小候选。实际窗口显示仍阻塞 Rust GUI 验收、最终逐包裁剪及应用资源测量。
