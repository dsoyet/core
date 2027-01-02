# M6 · Windows 11 Pro x64 en-US 26200.10251

2027-01-02，CS64。安装介质为 `dist/m6/minimal.iso`，SHA-256 为 `6BBFAAA14A0B2F70850101B7FA1AB8E69A93B74A386CC8C4A2EB6BD416B96E85`。lab.iso、测试口令和应答文件仅在单独的验收介质中。

| 字节 | M5 | M6 | 减少 |
| --- | ---: | ---: | ---: |
| ISO | 9,542,248,448 | 9,354,414,080 | 187,834,368（1.97%） |
| install.wim | 8,465,905,029 | 8,278,324,705 | 187,580,324 |

Converter 运行时间为 15:11:09–15:30:42，约 19 分 34 秒。额外离线复核为 15:30:51–15:36:51，含复核共约 25 分 42 秒。复核未写入镜像。使用 M5 v128m 源码副本、已校验 UUP 硬链接和原配置，仅开启 CustomList。保留宿主 dismhost 缓解配置。未重建 M5。

## 组件

按两份 install.wim 索引 1 的 Program Files/WindowsApps 下一级目录中的 AppxManifest.xml 去重，57 项降至 11 项。[46 项未集成清单](omitted.txt)包括 Store 和购买客户端、Widgets 的 WebExperience、Teams、Xbox 应用、新闻、天气、Phone Link、Outlook、Office Hub，也包括记事本、终端、计算器及部分编解码器。保留 DesktopAppInstaller、SecHealthUI 和九个依赖。Store.Engagement 为依赖库。

默认用户配置中删除 OneDriveSetup 首次启动项，保留系统安装器。Recall 离线为 Disabled，安装后为 DisabledWithPayloadRemoved。Copilot 未出现在 M5 和 M6 的 WindowsApps 差集中，不能据此认定系统 AI 组件已移除。DISM 可选功能仅列出 Windows-Defender-Default-Definitions，常规包枚举未提供可完整卸载 Antivirus 的独立包。未关闭防护或改动组件保护。

## 安装方式

QEMU q35、WHPX、8 vCPU、8 GiB、80 GiB 空白独立 qcow2、无网卡。EDK II 从成品光盘进入 [Windows Setup](setup.png)，在该 WinPE 中使用 [DISM 部署](deploy.png) 和 BCDBoot，GPT 包含 ESP、MSR、系统和恢复分区。当前 QEMU 无 TPM 后端，未走交互式安装向导的硬件资格检查。测试应答文件只处理 OOBE 和首次登录。

## 运行结果与限制

- [首次桌面](desktop.png)及[客体记录](first.txt)确认 UEFI、Windows 11 Pro、Explorer 和 26200.10251。预配保留上述 11 项及 Edge。Store 客户端、Copilot 应用、WebExperience、Teams、Phone Link 和清单中的其他消费应用未见注册。两个常见安装路径均未发现 OneDrive 客户端。开始菜单仍有占位项。系统包 MicrosoftWindows.Client.CoreAI、Microsoft.AIFabric.CBS.1.6、Microsoft.XboxGameCallableUI 及 Edge 仍在。联网后的推广、系统更新和应用回填未测。
- WinGet v1.6.10121、OpenSSH 客户端 9.5p2 可运行，AppXSvc 正在运行，App Installer 清单可读。SSH Server 为 NotPresent，ssh-agent 默认禁用。RDP 客户端 COM 版本 10.0.26100，TermService 手动启动。Windows Update Session 可创建搜索对象。未测在线更新、第三方 MSIX 安装、SSH 和 RDP 实际连接。
- WinRE 已启用并定位至分区 4。DISM CheckHealth 返回 0，未发现组件存储损坏。SFC /verifyonly 达到 100%，未发现完整性违规。未测恢复启动或修复安装。
- Hello.Face 已安装，NgcSvc、NgcCtnrSvc 正在运行。webauthn.dll 存在。第三方 Passkey Provider 注册和认证未测。HypervisorPlatform 和 Microsoft-Hyper-V-All 可枚举，默认禁用。未测启用及嵌套运行。宿主 WHPX 不作为客体功能证据。
- 待真机验收包括 TPM、Hello 登录、生物识别、第三方 Passkey、Hyper-V/WHPX、GPU 加速、消费级驱动、无线、蓝牙、音频、触控板和笔记本电源管理。虚拟机仅确认 Power、Audiosrv 服务及 powercfg 枚举结果。
- [重启](restart.png)后[再次到达桌面](rebooted.png)。[第二轮记录](second.txt)显示客体 LastBootUpTime 从 07:39:11 变为 07:43:20，Explorer、WinGet、WinRE、Defender 与 DISM 正常，46 项均未重新注册。客体时间与宿主相差 8 小时。[补充探针](probes.txt)依次为 Windows Update 搜索对象 Online 属性、App Installer 清单、RDP 组件和服务、SFC 结果。
- 客体执行 shutdown /s /t 45，宿主 WaitForExit 返回成功，无强制终止。宿主未取得进程退出码。[关机后检查](shutdown.txt)未发现 qcow2 错误。QEMU 启动曾报告 Ignoring request for interrupt vector 0，未观察到启动或操作异常。

本次通过离线部署、两次桌面启动、重启、关机和完整性检查。上述未测功能仍需补验，不能将组件存在视作端到端验收通过。
