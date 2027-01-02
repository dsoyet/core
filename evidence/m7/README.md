# M7 · Windows 11 Pro x64 en-US 26200.10251

CS64 物理机生成 [ISO](../../dist/m7/minimal.iso)，[SHA-256](minimal.sha256) 为 `4705D04D38CD182696EB87D4A25AEC684FC106606BF3C65F92E835D5D01D5283`。空白 QEMU 盘的测试口令与应答文件仅在单独的实验光盘。上游 [BatUtil v128m](https://github.com/abbodi1406/BatUtil/tree/4c02e02d86d2f01e4ef556bc6a080382bd21cae4/uup-converter-wimlib) 与 M5 校验归档的主脚本按行一致。见 [fork](https://github.com/dsoyet/BatUtil/tree/6d2280111537b4a0c100d6b81ff46a30007a34f9/uup-converter-wimlib)、[差异](converter.patch) 和 [配置](https://github.com/dsoyet/BatUtil/blob/6d2280111537b4a0c100d6b81ff46a30007a34f9/uup-converter-wimlib/components.json)。

## 组装边界

- 缓存有 19 个 ESD、76 个 CAB、2 个 MSU、1 个 WIM 和 2797 个应用包。73 个 CAB 可提取 update.mum，其中 69 个按需包、1 个功能包、3 个更新。[包声明](packages.csv) 列出 capabilityIdentity 与父包候选。父包有平台和架构条件，不能将其全部当作必选依赖。WOW64 与 amd64 可能映射到同一能力。
- professional_en-us.esd 只有安装介质、恢复环境和 Pro 三个索引。Foundation ESD 是包含清单与资源的包。此输入集没有另一个更小的可启动桌面 Edition。索引 3 已定义文件树、硬链接、ACL 和 CBS 清单，资源分散在语言、EditionPack、EditionSpecific、基础、Shell 与按需包中。此路径使用原生 Pro 索引，不走虚拟 Edition 的 Set-Edition。
- 增量实验证实，只引用原始 ESD 提取索引 3 的 Windows/System32/psr.exe 返回 wimlib 55。将 StepsRecorder amd64 CAB 展开并用 XPRESS 捕获为引用 ESD 后提取成功，SHA-1 与元数据同为 5fa0b39eafecc2dbfb1a1c3e5bd2c7f0de6c643a。单独省略这个 CAB 不能得到无该组件的完整 Pro 文件树。
- assemble.py 遍历所选索引的资源哈希，减去自带资源，再从各引用的 blob 表按顺序补全。缺失则停止。88 个候选中有 87 个贡献 36929 个不同资源，FoDMetadata 未贡献额外资源。[引用计数](references.csv) 受查找次序影响，不能据此认定每个引用都是唯一来源。未重写签名 CBS 清单，也未证明所有其他 Windows 输入都无法加法组装。
- 选定 desktop 配置后，select.ps1 展开功能组依赖，拒绝未知或冲突的能力。在安装索引首次挂载、应用和更新集成前交由 CBS 移除未选能力，提交前重新核对。tablet 额外选择手写和数学识别，未构建。功能组依赖属于手工策略，CBS 负责实际维护约束。当前白名单覆盖该输入的已安装 FoD，不涵盖任意 CBS 包和所有 Optional Features。
- [原始能力](before.txt) 48 项。桌面配置移除英语手写、数学识别、Steps Recorder、旧版 Windows Media Player 和扩展壁纸。更新后 [42 项](after.txt)。WMIC 随更新消失，M6 也没有，不能算为 M7 成果。ISE 的移除事务返回 0x80070005，保留并放弃失败挂载。OneSync 的桌面和账户依赖未排除，保留。首轮参数错误和 WMIC 校验失败后分别复用了基础导出及应用已提交的 WIM。未再次从头构建。
- SSU、KB5054156 启用包、.NET 与 KB5143579 等通过上游更新路径集成。索引 2 导出 WinRE，集成 SafeOS，恢复镜像加入安装 WIM，启动环境应用 LCU 后生成 boot.wim。索引 1 提供 Setup 文件布局。构建未调用修改宿主 dismhost 缓解设置的分支。早期运行沿用了上游清理宿主 DISM 日志及临时 MUM 的命令，无法追溯具体被清理的文件。已在 fork 移除这两处通配清理并隔离 DISM 构建日志。

## 保护与限制

安全、启动、更新维护与驱动单独保留。包括 Defender、凭据和证书基础、UEFI、WinRE、CBS、Windows Update、PnP、Wi-Fi 和以太网驱动、DirectX 数据库、Hello Face、OpenSSH Client。沿用 M6 的 App Installer、SecHealthUI 及运行时选择和默认用户 OneDrive 自启动移除。未清除系统中所有 OneDrive 文件，未强删 CoreAI、AIFabric、XboxGameCallableUI、Edge、受保护服务或任务。未验证联网回填和未来累积更新。

在已有 M5 输入和 M6 工具的 CS64 上使用 task m7:build，目标 dist/m7 须尚未创建。平板配置可使用 task m7:build -- tablet。task m7:control 和 task m7:install 分别运行 M6 和 M7 光盘，按键进入光盘，在 WinPE 使用 Shift+F10 运行实验光盘 deploy.cmd。task m7:compare 比较清单族。task m7:server 读取既有服务器 ISO。

## 测量口径

两版 Windows 11 使用同一 q35、WHPX、8 vCPU、8 GiB、80 GiB 空白 qcow2、UEFI、标准 VGA、无网络。[Setup](setup.png) 启动后 [DISM + BCDBoot 部署](deploy.png)，未验证交互式安装向导或 TPM 硬件资格。首次登录执行检查和 SFC，重启后等待 90 秒并按约 2 秒间隔采样 15 次。内存按可见物理内存减空闲计算，CPU 为客体总处理器计数器。无主窗口进程仅作后台近似。启动时间从客体内核启动到 Explorer 进程创建。磁盘为 C 盘已用字节。单次测量，M6 与宿主构建部分重叠，不作性能因果推断。

[清单族](families.csv) 按 servicing/Packages 下 MUM 的首个波浪号前缀去重。M6 有 1127 族，M7 有 1098 族，减少 29 族，其中 26 族在 Server 介质也存在。Server 有 2596 族，含服务器角色及多版本维护内容。清单族数量不能替代 DISM 已安装包数量。Server 使用 2026 年 12 月现有四索引 ISO 中的索引 2，介质体积不可直接与单索引 Pro 等同。

## 结果

| 指标 | [M6](m6.txt) | [M7](m7.txt) | [Server 2025 Standard Desktop Experience](server.json) |
|---|---:|---:|---:|
| ISO 字节 | 9354414080 | 9267816448 | 8711145472 |
| install.wim 字节 | 8278324705 | 8191706557 | 7801615001 |
| 安装后 C 盘已用字节 | 27880677376 | 27777085440 | — |
| 已安装系统包 | 76 | 65 | 65 |
| Optional Features 总数 / 已启用 | 137 / 14 | 136 / 13 | 318 / 42 |
| 已安装能力 | 47 | 42 | 24 |
| 无主窗口进程 / 总进程 | 118 / 120 | 118 / 120 | — |
| 运行服务 | 88 | 88 | — |
| 计划任务 | 249 | 248 | — |
| 空闲观察期内存 MiB | 2096.6 | 2090.6 | — |
| 空闲观察期 CPU | 5.6% | 6.2% | — |
| 内核至 Explorer 秒 | 9.77 | 7.00 | — |

Server 为只读离线查询，未启动现有日用盘或新建基线。Server 同样安装了 Steps Recorder、英语手写、数学识别和旧版 Media Player，未安装扩展壁纸。M7 仍包含 Server 没有的客户端网络驱动及 Hello Face 等能力。包数量相同不能说明组成相同。两次 Windows 11 测量分别见 [M6 JSON](m6.json) 和 [M7 JSON](m7.json)。

M7 减少 11 个已安装包、5 项已安装能力、1 项已启用功能和 1 个计划任务。ISO、WIM 和安装后空间分别减少 86597632、86618148 和 103591936 字节。安装后的 42 项能力与更新后的离线清单逐项一致。进程与服务数量未减少，CPU 略高，未证实性能改善。

[首次桌面](desktop.png)、[重启](restart.png)、[再次登录](rebooted.png) 和正常关机完成。两轮 CheckHealth 均为 0，SFC 未发现完整性违规。客体版本 26200.10251，Explorer、Defender、NgcSvc、NgcCtnrSvc 和 AppXSvc 运行。WinGet 1.6.10121、OpenSSH Client 9.5p2 可执行。Windows Update 搜索对象创建成功，App Installer 可枚举，WinRE 启用，Recall 为 DisabledWithPayloadRemoved。HypervisorPlatform、Hyper-V 可枚举但禁用，ssh-agent 禁用。开始菜单有占位项。QEMU 报告 Ignoring request for interrupt vector 0，未观察到启动异常。关机后 [M6](m6-disk.txt)、[M7](m7-disk.txt) 磁盘检查无错。

待真机验证 TPM、Hello 登录与生物识别、Passkey 和第三方 Provider、GPU 加速、驱动、无线、蓝牙、音频、触控板、睡眠休眠与唤醒、Hyper-V/WHPX。未验证联网更新、WinRE 恢复启动、完整 Win32 兼容性及 SSH 实际连接。源码审阅覆盖此次实际构建路径，未逐行审完全部非目标分支及附带脚本。未实现从独立最小内核按任意 CBS 包白名单生成桌面。
