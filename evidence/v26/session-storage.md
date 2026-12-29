# V2.6 普通用户登录和系统占用

2026-12-29，CS64。用 [V2 九包构建](../../V2.md) 的只读驱动层做新差分盘实验。独立登录未通过。保留当前受限令牌，不将其视作普通用户隔离边界。资源结果见 [storage.json](storage.json)。

## 本地普通用户

在没有其他实验占用显示和端口时运行 `task v2:lab`，等桌面就绪后执行 `task v2:test-logon`，最后 `task v2:lab-stop`。只用新的实验盘。脚本经已知主机密钥验证 SSH，在一次正常重启中于交互桌面的原启动器之前执行 [探针](../../tests/logon.c)，然后还原 desktop.cmd。随机口令仅在内存中生成，删除测试账户，临时用户目录留在实验盘。脚本成功仅表示探针采集完整。

本次实验盘为 `f19356dab31b42c788e56f96a28c7d8b`。SCM、令牌与进程跟踪得到以下结果。

- 默认会话 1 的 Winlogon 属 SYSTEM，userinit.exe 和 cmd.exe 属 Administrator，窗口站和桌面为 WinSta0\Default。注册表 Shell 值为 `cmd.exe /k %windir%\start.cmd`。未查到 AutoAdminLogon。与微软文档中的 [Validation OS 启动脚本](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/validation-os-run-an-app-on-boot) 一致。
- 普通本地账户创建、LogonUser 交互登录、LoadUserProfile 都成功。主令牌的目标会话为 1，登录 LUID 0-d559，无有效 Administrators 成员资格，独立目录为 `C:\Users\CoreLogonProbe`。
- 原始控制台令牌有未启用的 SeIncreaseQuota、SeBackup、SeRestore，已启用 SeImpersonate，**没有 SeAssignPrimaryToken**。在相同显式桌面、用户环境块和固定无操作命令下，[CreateProcessAsUser](https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-createprocessasuserw) 返回 1314。调用者缺少为其他用户分配主令牌的权限。既有同账户受限令牌符合该 API 的例外条件。
- [CreateProcessWithToken](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-createprocesswithtokenw) 和 [CreateProcessWithLogon](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-createprocesswithlogonw) 都返回 1060，查询 seclogon 服务同样返回 1060。System32 可见 winlogon.exe、userinit.exe、lsm.dll、winsta.dll，未见 seclogon.dll 或 LogonUI.exe。官方 ISO 全部 238 个 CAB 的文件列表也未见这两个名称。未证实单补一个 DLL 即可恢复登录。
- NetUserDel 成功。原桌面启动器的 SHA-256 复核一致，Shell 仍报告 `Administrator elevated=0 admin_effective=0 integrity=8192`。最初测试脚本误判 Nu 路径查询，改用目录枚举。首次完成采集后 CMD 输出的尾空格导致断言失败，已修正并用原始记录复核。

只读检查该实验盘的 NTFS ACL。Administrator 目录有对自身 SID 的全权许可，受限启动器保留此 SID。实验数据卷上的 Git、Codex、Config、Chromium、Projects、Zed 目录也由该 SID 持有，Authenticated Users 有 `0x1301bf` 许可。直接更换启动 SID 仍会共享这些目录。没有读取常用盘中的用户文件。

[非交互服务](https://learn.microsoft.com/en-us/windows/win32/services/interactive-services) 若用作登录服务，须能在目标会话创建进程、加载配置、控制 [窗口站](https://learn.microsoft.com/en-us/windows/win32/winstation/window-station-security-and-access-rights) 及 [桌面](https://learn.microsoft.com/en-us/windows/win32/winstation/desktop-security-and-access-rights) 的 ACL，避免保留可交互的管理员 `cmd /k`，并使用按 SID 隔离的全新用户数据。单独代启子进程仍保留当前 Winlogon 身份。没有新增特权服务、保存登录口令或向管理员及普通用户分配新特权。以上结论限本版本和已测启动路径。

## 系统和应用占用

固定历史镜像、对应的 build.json、power.json 及 audit.json 都在原位置且已停机时，运行 `task v2:storage`。依赖本机固定 ISO、Scoop QEMU 11.2、7-Zip 和 uv。输出为 `dist/v26/storage.json`、`dist/v26/cab-files.json`。可在独立工作树用 `uv run scripts/v26-storage.py <原工作树的dist路径>` 只读引用归档。

基础盘实占从 1080.25 MiB 增到 2525.94 MiB，增量 1445.69 MiB。**应用占增量的 86.95%**，四个新增包可归属的文件占 12.47%。其余 8.38 MiB 包括其他系统文件、元数据和未归属区间。下表按 MiB 取两位小数。

|基础盘分项|V1 五包|V2 九包|
|---|---:|---:|
|五包可归属组件|330.61|330.61|
|新增四包可归属组件|0|180.27|
|多包共享组件|42.70|42.70|
|其他系统文件|524.55|529.05|
|Nushell|84.69|84.69|
|Chromium|0|662.33|
|Zed 含本地 DXVK|0|284.62|
|Codex ACP|0|178.96|
|Git|0|122.62|
|Shell|0|5.29|
|SSH 客户端|0|3.21|
|浏览器测试页|0|0.01|
|NTFS 元数据|85.83|88.34|
|分区外及其他分区|10.44|10.44|
|QCOW2 额外分配|0.56|0.81|
|NTFS 未归属区间|0.87|2.00|

逐层以 `qemu-img info` 的 actual-size 为总量，以 `map` 中 depth 为零的 data 区间与 NTFS 当前分配的簇相交。每个在用 MFT 记录只计一次，硬链接不重复，稀疏段不计，驻留数据归入 MFT。另有 4096 字节 Core 辅助文件在两盘相同。CAB 匹配按九包统一的组件名与 WinSxS 路径及清单，只有唯一归属才独立计量。共享组件、其他系统文件、未归属区间分别保留。清单归属不能直接预测去掉一个包可节省的字节数。定制 WIM 在应用复制前从 344.94 增至 426.69 MiB。

Venera **不占基础盘**。只读安装层另有 289.25 MiB，其中按 15 个驱动文件名归属 238.00，NTFS 元数据 15.27，其他系统文件 26.75。归档重启测试的系统写层另有 29.44，其中 NTFS 元数据 14.11，其他系统文件 9.66。写层按分配的 QCOW2 簇与关机时文件位置交叠，会含随同复制的相邻未更改数据，不能推断每个文件的实际修改字节数。独立只读数据模板 65.50，测试用户盘差分 1.125。常用用户盘 85.62 为 V2 先前观测，不参与本次增长计算。

## CAB 与运行差异

表中 DLL、SYS、EXE 是各包及匹配的语言和 WOW64 归档内的文件项数量，含跨包重复项。中性包 `update.mum` 直接引用的子包列于 JSON 的 updates。九个选择合计匹配 32 个包文件，另有系统基础包和语言包。保留 GenImage 和 DISM 官方维护路径。

|显式包|DLL / SYS / EXE|归属 MiB|依据及保留范围|
|---|---:|---:|---|
|Apps|40 / 0 / 24|76.04|零包的 Nu 配置目录与 chcp 异常在 V0 增加该包后恢复，提供完整控制台宿主。|
|PnP|23 / 1 / 12|16.75|pnputil 和设备安装，供 Venera 部署使用。|
|Graphics|196 / 34 / 10|186.24|DWM、DirectComposition、图形运行依赖和系统驱动。无包对照的窗口交换链失败。|
|Graphics-UXTheme|29 / 1 / 0|21.92|Rust 窗口启动依赖 SetWindowTheme。|
|TerminalServices|49 / 4 / 6|29.65|LSM、winsta 等。四包对照未出现动态扫描，具体子依赖未分离，不启用 RDP。|
|Audio|51 / 1 / 4|22.91|补齐 Zed 的 MMDevAPI 和 msdmo。与 Graphics 均引用 MMECoreBase，mmcss.sys 在其他包也可见。|
|DeveloperTools|91 / 0 / 12|41.65|补齐 Zed 的 UIAutomationCore，同时带入事件查看器、MMC 和 NetFx-Shared 子包。|
|Fonts|0 / 0 / 0|89.96|50 个 TTF 及 2 个 TTC，包括 micross、msgothic、mingliub 和 simsunb，补齐单一 lucon 的界面字体。|
|CJKFonts|0 / 0 / 0|25.75|实际只有 malgun.ttf 和 gulim.ttc 两个现代字体文件。仅能确认扩展字形覆盖，未证明中文工作流单独依赖此包。|

V1 和 V2 离线驱动数均为 165。运行态 Windows 目录 DLL 计数从 2611 增至 2887。运行服务从 26 增至 29，增加 AudioEndpointBuilder、Audiosrv 和 BrokerInfrastructure。进程从 37 增至 42，增加两个 svchost，各一个 conhost、cmd、user 和 shell，减少一个 nu。两组启动流程不同，不能把全部进程差异归因于 CAB。本次未手工删减系统文件或改动镜像。
