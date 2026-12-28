# core

M0 在 CS64 上从官方 WIM 离线构建 Windows Server 2025 Standard Server Core。输入路径见 `scripts/common.ps1`。默认使用 Scoop QEMU 11.2.0 的 x86_64 模拟器、qemu-img 和 EDK2，固定 `-cpu host -accel whpx`，不回退至 TCG。使用 PowerShell 7 和 Task，SSH agent 须提供唯一的登录密钥。

## 操作

在项目根目录的 PowerShell 中依次执行 `task doctor` 和 `task build`，两项任务会通过 RunAs 请求管理员权限。构建从只读 ISO 查询版本，创建独立的 64 GiB 动态 VHDX，部署 WIM，注入 viostor 和 NetKVM，配置 SSH，生成 UEFI 回退引导并转换为只读 QCOW2。无需在客体挂载安装介质。构建前先停止已有项目虚拟机，串行执行任务。

使用普通权限执行 `task test`。每次测试使用全新差分盘，依次验证首次配置原地重启、连续五次 SSH 正常重启、两次冷启动和正常关机。测试后虚拟机保持关闭。

- `task clone` 新建并选中差分盘，保留旧盘。
- `task boot` 以标准 VGA 无窗口启动当前差分盘，首次使用自动创建。`task boot -- -Winq` 显式选择相邻 buildroot 的 `dist/m23/host/bin/bin`，仅为 M2 保留。
- `task ssh` 通过 127.0.0.1 的 2201 端口登录 Administrator。
- `task audit` 在运行中的客体采集组件和资源数据。
- `task stop` 通过 SSH 请求正常关机并等待 QEMU 退出。
- `task clean` 清理已卸载的构建中间盘，保留基础镜像、差分盘和报告。

`dist/current` 指向当前构建编号，`dist/build-<编号>/build.json` 记录来源、校验值、版本和耗时。该目录的 `active` 指向差分盘子目录，其中保存 `test.json`、`audit.json` 和 QEMU 日志。SSH 主机密钥首次连接时按差分盘单独信任。基础盘与中间盘含随机生成的初始口令，应将整个 dist 视作敏感数据，仅限本机使用。


## 验收口径

同一个 QEMU 进程完成首次配置重启和五次 SSH 重启。QMP 仅在测试时监听 127.0.0.1 的 44201 端口以核对 RESET 事件。每轮检查进程 PID 和创建时间、客体启动时间、正常关机事件、Administrator 密钥登录、DHCP、viostor 和 NetKVM 的 PnP 状态。两次冷启动各启动新进程。

启动耗时截至首次成功执行 hostname，包含 SSH 轮询。重启耗时含 3 秒关机延时。第二次冷启动通过探针后静置 30 秒，再每秒采集一次 CPU，共五次。服务、进程和内存是审计时的快照，含审计开销。Feature 统计已启用的 DISM OptionalFeature，驱动包包含系统内置项。

SSH 仅允许管理员密钥登录，防火墙规则限定 QEMU 用户网络网关 10.0.2.2。首次配置日志位于客体 `C:\Core\init.log`。

## M0 基线

2026-12-28，CS64，Windows Server 2025 Standard Server Core 10.0.26100.34034 x64 en-US，索引 1。Scoop QEMU 11.2.0，8 vCPU、8 GiB、q35、标准 VGA、VirtIO Block 和 Network。构建编号 cfea26dd4ce34c559620dfc6117135ce。

构建 111.72 秒（部署 74.70 秒，转换 5.10 秒）。首次 SSH 106.68 秒，五次原地重启平均 13.68 秒，冷启动 6.31 和 6.29 秒。QCOW2 长度 8,342,339,584 B，分配 8,066,367,488 B，系统分区已用 10,790,436,864 B。客体已用 / 空闲内存 1,195,868 / 7,186,156 KiB，空闲 CPU 平均 6.4%。69 个进程、46 个运行服务、24 个启用 Feature、12 个已安装 Capability、367 个驱动包。
