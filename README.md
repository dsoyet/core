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
