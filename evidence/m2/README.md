# M2 · Windows Server 2025 驱动兼容性

2027-01-02，AMD64 Datacenter 26100。当前不纳入默认 ISO。只读采集及离线签名实验已完成。没有满足现行要求的安装包，实机安装、卸载、重启和功能验收尚未通过。

| 主机 | 实例前缀 | 初检 → 复检 | 功能 |
|---|---|---|---|
| .2 AZW ME Pro | PCI\VEN_8086&DEV_125C&SUBSYS_00008086&REV_04 | 28 → 28 | 无 I226-V 接口可测 |
| .2 | BTH\MS_BTHPAN | 28 → 28 | 未绑定 |
| .3 Lenovo 82WM Legion R9000P ARX8 | ACPI\ELAN06FA | 28 → 28 | 未枚举下游 HID |
| .3 | BTH\MS_BTHPAN | 28 → 28 | 未绑定 |

四项均为 0xC0000490，无已绑定 INF、版本或服务。Kernel-PnP/Configuration 事件 400 的 Driver Name 为 null，PCI 和 ELAN 另有 430。两次 SSH 成功，IPv4 地址集合与启动时间相同。Realtek 有线链路分别为 10 Gbps 和 1 Gbps，两机 Wi-Fi 均 Up。未验证其他业务。原始 JSON 随本地交付包提供，不将主机实例和网络明细写入 Git 历史。

## 原包与目录实验证据

两份本地英文 ISO 来自 E:\HD\ISO，具体文件名和 SHA-256 见 sources.csv。Windows 11 Enterprise LTSC 2024 对应 24H2。ISO 未另向发行渠道验证，提取的目标文件独立验签。[Intel 31.3 发布页](https://www.intel.com/content/www/us/en/download/838943/intel-network-adapter-driver-for-windows-server-2025.html) 的 [Wired_driver_31.3_x64.zip](https://downloadmirror.intel.com/931385/Wired_driver_31.3_x64.zip) 复用 M1 的 intel.zip，另核对发布页 SHA-512。

两个 boot.wim 的 1、2 和客户端 install.wim 的 1、2、Server install.wim 的 2、4 找到目标文件。Server 安装索引 1、3 未提取到目标 INF，制作 Core 镜像不能预设它们存在。PE 只有 hidi2c。检查了 Windows/INF、System32/drivers、DriverStore/FileRepository 和 WinSxS。后者还含差分载荷，不将其作为独立驱动。DriverStore 没有同名独立 CAT，按 servicing/Packages 的 MUM 关联提取 CBS 目录。实际覆盖关系见 files.csv，匹配到第一份有效 CAT 即停止。

Windows SDK 10.0.22621.0 SignTool verify /pa /c 验证 39 条 INF、SYS、DLL 记录，含重复索引和路径。25 条 CAT 记录的 Authenticode 均 Valid。15 份 INF 的离线实验副本均无法通过原 CAT，退出码 1。未修改 SYS。该实验验证目录成员及一般信任链，不能替代内核加载、PnP 排名或启动测试。两机 DriverStore 的四个目标文件均显示 Valid / Catalog，哈希与 Server 安装索引 4 一致。

## M2.1 · I226-V

硬件 ID 包含 SUBSYS_00008086，通用 125C 是其兼容 ID。LM 为 125B，IT 为 125D。NDIS68 和 WS2022 的 e2f.inf、e2f.sys 分别同哈希，版本 1.1.4.46。三个客户端 DDInstall 主段 E125B/C/D 除标题外相同，调用 e2f.sys。通用段没有 125C。W11 的 e2fn 2.1.5.12 三者共享 I226 安装定义和 e2fn.sys，通用段仅覆盖其中 LM 和 IT。两套二进制不同。不能凭文件相同强选 IT 或 LM。

[社区仓库](https://github.com/h0ly0ne/Intel-I219-V-I225-V-and-I226-V-for-Windows-Server) 的 README 主要演示 I219。另取 [WS2025 INF 文本](https://github.com/h0ly0ne/Intel-I219-V-I225-V-and-I226-V-for-Windows-Server/blob/4e55627376fda4c78964c6e0a85ebf16c637fce3/PRO2500/Winx64/WS2025/e2fn.inf) 核对，2.1.5.7 把 125C 放入 ProductType 3、最低 26100 段。与当前包版本不同，未使用社区 SYS。[Zima](https://shop.zimaspace.com/pages/zimaboard2-intel-i226-v-windows-server-driver) 确认的是 Server 2022 案例，明确不保证 2025。diff 是针对当前包的最小模型行实验，e2f 复用现有 125C 节，e2fn 指向通用 I226 节，未验证可安装性。

## M2.2 · ELAN06FA

兼容 ID ACPI\PNP0C50 指向 HID over I²C。触控板用途待下游 HID 证实。三个 AMD I²C Controller 均使用已签名 amdi2c.inf 1.2.0.99，amdi2c、SpbCx 运行中。hidi2c 还引用 pci.inf 的 PciD3ColdSupported.HW。两套介质各自 PE 与安装系统的 hidi2c INF/SYS 哈希一致。客户端 26100.1150 与服务器 26100.7309 的 INF 逐行仅 DriverVer 不同，均限定 NTamd64...1。SYS 哈希不同。PE 能加载不意味着 Server ProductType 3 适用。[Lenovo 82WM](https://pcsupport.lenovo.com/us/en/products/laptops-and-netbooks/legion-series/legion-pro-5-16arx8/82wm/downloads) 下载 API 返回 403，未取得可核验的 OEM ELAN 包，不能断言不存在。

[Fekir](https://fekir.info/post/windows-server-on-a-laptop/) 使用 PE 文件并调整模型限定，需放宽安装时签名检查。[MDL 第 4 页](https://forums.mydigitallife.net/threads/solved-windows-server-hid-i2c.84373/page-4) 有不同版本的成功反馈，也有重启后加载失败报告。保留 SYS 的目录签名不能恢复修改后 INF 的签名。[NTLite](https://ntlite.com/community/threads/enable-touchpad-support-windows-server-2025.5261/) 建议集成总线、HID 和 OEM 包，可用于缺组件镜像。当前实机已有匹配 Server 介质的文件，重复注入没有消除型号段限定。

## M2.3 · Bluetooth PAN

两机 bthserv、BTHPORT、NDIS 正常运行，分别为 MediaTek 和 Generic Bluetooth Adapter，蓝牙枚举器已签名。BthPan 是虚拟 NDIS 网络接口，依赖蓝牙协议栈和支持 NAP 的对端。客户端 bthpan 26100.1150、服务器 26100.33822，INF 逐行仅 DriverVer 不同，SYS 哈希不同。两者都精确包含 BTH\MS_BTHPAN，但仅限客户端。[Microsoft 社区回复](https://techcommunity.microsoft.com/discussions/windowsserver/bluetooth-and-wireless-display-not-working-on-windows-server-2022/2223394/replies/4357859) 修改两处装饰并临时放宽签名检查。实测两处修改让原 CAT 失配，无需更换蓝牙射频驱动。

## 复现及恢复边界

在 PowerShell 7 中使用 Task、7-Zip、rg、Windows SDK SignTool。使用新的输出目录。采集阶段默认拒绝覆盖旧 JSON。提取操作只读原 ISO，临时展开 WIM 后删除本次生成的 WIM。

~~~powershell
task drivers:extract -- -Iso E:/HD/ISO/en-us_windows_11_enterprise_ltsc_2024_x64_dvd_965cfb00.iso -OutDir dist/m2/images/11_enterprise_ltsc_2024
task drivers:extract -- -Iso E:/HD/ISO/en-us_windows_server_2025_updated_dec_2026_x64_dvd_fb0e1986.iso -OutDir dist/m2/images/server_2025_updated_dec
task drivers:check -- -IntelZip D:/input/intel.zip -SignTool D:/sdk/x64/signtool.exe
task drivers:collect -- before
task drivers:collect -- after
task drivers:accept
~~~

将两个示例输入路径替换为实际路径。diff 为可读文本，UTF-16 INF 应由脚本重建。安装入口限目标机本地，审批表为空。实机使用未批准的 bthpan.inf 测试四个实例，均在 PnPUtil 前终止。未执行安装命令。后续流程尚待验证。

1. 先用断网、无共享写入的 26100 测试 VM 建立快照，保持默认启动和签名策略。仅用完整签名原包测试暂存、匹配、事件、重启及卸载。虚拟机没有目标硬件时只能验证包处理。涉及策略变更须另行提交具体实验并获授权。现阶段只做了独立目录实验。
2. 有可用包后复核所有模型、依赖、服务、文件哈希和 CAT。仅允许不影响其他实例的独立原包。审批表以 INF SHA-256 为键，记录 InstanceId、Catalog 和 Files 相对路径到 SHA-256 的映射。实机先建立可恢复备份和带外控制台，保存 pnputil /enum-drivers /files、路由、接口、启动时间和 before 记录。网络或启动风险另行确认。
3. 单项执行 scripts/m2-install.ps1，默认只预检。通过审核并明确授权后才使用 Apply、RecoveryReady，网络还需 NetworkChangeApproved。执行 pnputil /add-driver <原厂.inf> /install，不自动重启。记录新分配的 oemNN.inf，3010 停止。任何异常停止后续设备。
4. 回滚前确认 oemNN.inf 是本次新增且只由目标实例使用。通过控制台执行 pnputil /delete-driver oemNN.inf /uninstall，不强制删除，不删除系统内置包。核对网络、事件、SSH 及设备基线。若无法安全卸载，停止并由控制台按备份恢复，重启另行确认。未实测回滚。
5. 复检设备码、签名、服务、版本和事件。I226-V 接已知 2.5G 对端，验证 LinkSpeed、指定源地址双向传输、校验和与接口计数增量。触控板在本地测试移动、点击、双指滚动、多指手势与登录界面。两机 PAN 分别连接 NAP，确认 DHCP、指定 PAN 源地址访问对端与外网，排除有线或 Wi-Fi 代传。均需记录对端及实测结果。
6. 获授权重启后运行 task drivers:collect -- reboot 和 task drivers:accept，核对启动时间改变、相同绑定并重复功能测试。脚本只评估绑定及持久性，功能须单独记录。未全部通过不得集成。

