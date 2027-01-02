# M4 · Radeon 610M 真机修复

2027-01-02，192.168.1.3，Lenovo 82WM，Ryzen 9 7945HX，Windows Server 2025 Datacenter AMD64 26100。安装一次，正常重启一次。最终 AMD、NVIDIA 均为 Code 0。原有 SSH、以太网和 Wi-Fi 可用。

## 诊断和选包

BIOS LPCN44WW。Lenovo WMI 的 GetIGPUModeStatus、GetGSyncStatus 均返回成功且 Data=0。两块物理 GPU 同时枚举并可分别执行 GPU 命令，符合混合模式。未读取 BIOS 画面或改变 MUX，无法仅据此确定屏幕实时走线。安装前另有两个 RDP 间接显示会话，重启后 SSH 采集时未出现。全量 Hardware ID、Compatible ID、服务和候选见 before.txt、after.txt 及 final.json。

- 核显的 PCI\VEN_1002&DEV_164E&SUBSYS_3C5117AA&REV_D8 精确命中原版 u0413053.inf 的 AMD164E.21。原 Display 模型段为 NTamd64.10.0.1..16299，ProductType 1 只适用于客户端，Server 的值为 3。系统 Build 足够，限制在产品类型。[Microsoft INF 规范](https://learn.microsoft.com/en-us/windows-hardware/drivers/install/inf-manufacturer-section)
- setup-before.txt 记录实际向导搜索位置为旧系统 G 盘 DriverStore。Selected Driver 为 display.inf / MSBDA，仅 amduw23e.inf 被选作 Extension。它不提供显示 KMD。向导返回 SUCCESS 不代表装上 AMD 基础驱动。日志没有证实向导单独扫描了 D 盘导出文件。D 盘与 G 盘基础包 136 份文件哈希一致，故二者具有同一适用性限制。
- 原件位于 D:\HD\Display adapters\AMD Radeon(TM) 610M_32.0.11016.14003，版本日期 2025-02-18。原 CAT 的签发主体为 Microsoft Windows Hardware Compatibility Publisher，另 135 个文件均通过 SignTool verify /pa /c。original.csv 的 CAT=0 为验证成功。原 INF 和 CAT 的 SHA-256 分别为 50A669B9E5BBC872C1B97087ED1A7A01DC4AE94E68D174AEDDEDE1DE6CBF6E58 和 5265C87AC645A284849B56F9967BFD1603764718F45A110A292EA1AE8307ED0C。
- [AMD 7945HX 官方下载](https://www.amd.com/en/support/downloads/drivers.html/processors/ryzen/ryzen-7000-series/amd-ryzen-9-7945hx.html) 是通用 Adrenalin 渠道。[Lenovo DS562168](https://support.lenovo.com/us/en/downloads/DS562168) 面向 Legion Pro 5 16ARX8 Windows 11 x64。比较限于发布渠道和目标系统，未下载这两套包，未认定导出包与线上版本相同。优先选用有本机精确 ID、旧系统副本和可验证原 CAT 的用户导出包。

## 安装与安全

仅保留本机 ID，指定 Server 26100 模型段，沿用 ati2mtag_DragonRange、KMD amduw23g 和用户态 D3D、Vulkan 驱动。删除可选 CopyINF、AddComponent、外部事件服务、额外 PCI 过滤包复制、附属 EXE 和共享 Vulkan 加载器复制指令。未运行 AMD 安装器，未添加 Adrenalin、录屏、更新或控制面板。派生包包含 120 份原始载荷、1 份新 INF 和 1 份新 CAT，详见 derived.csv 和 display.diff。保留显示驱动内的多媒体库。

按 M3 方式使用独立 SHA-256 目录签名，临时公钥信任仅用于 PnPUtil 安装，密钥在签名后删除，两个临时信任项在安装后删除。安装命令为 pnputil /add-driver C:\Users\Administrator\core-m4\package\u0413053.inf /install，退出码 0，发布为 oem15.inf，排名 00CF0000 优于 display.inf 的 00FB2008。Provider 为 Core M4 Lab。原 AMD SYS 为 Valid，运行文件 SHA-256 与原始导出完全一致。派生包已失去临时信任，Win32_PnPSignedDriver.IsSigned=False，不能当作微软签发的完整包复用。更新或重装可能需要重新生成和签署。未加入默认 ISO。

Secure Boot 保持 False、VBS=0、CI=2，当前 BCD 与基线相同，未启用测试签名或禁用完整性检查。WinRE 在安装前已确认可用。事件 400 记录 506 确认精确匹配。事件 411 记录 509 在安装时报告 Problem 0、Status 0xC00000E5，原因未证实。该记录早于重启，重启后未见同类新记录，相关系统及代码完整性警告查询为空。两块显卡都实际执行了工作。清理后再次核对两项服务、原始 INF 哈希及 SSH。

## 加速验收

| 阶段 | AMD 1002:164E | NVIDIA 10DE:28E0 |
|---|---|---|
| 安装前 | Microsoft Basic Display Adapter，display.inf 10.0.26100.1，未枚举 AMD Vulkan 设备 | oem2.inf 32.0.15.6094，三 API 通过 |
| 安装后 | oem15.inf 32.0.11016.14003，三 API 通过 | 原绑定不变，三 API 通过 |
| 重启后 | WDDM 3.2，D3D11/12、Vulkan 1.3.280 均通过 | WDDM 3.2，D3D11/12、Vulkan 1.3.280 均通过 |

探针按 PCI 厂商和设备号选择硬件，排除 Microsoft 软件设备。D3D11、D3D12 各自清除 64×64 渲染目标并逐像素读回。D3D11 使用默认请求级别 11_0，D3D12 查询最高级别 12_2。重启后追加 D3D11 计算着色器，4096 个整数各迭代 32 次并与 CPU 校验。Vulkan 使用物理设备图形队列执行 16 KiB 缓冲区填充并校验所有数据。验证离屏 GPU 加速，不覆盖游戏性能、独显直连、休眠或外接显示器。

## 复用与恢复

只针对本机、本版本、原始导出路径和旧系统 G 盘。Core 根目录使用 PowerShell 7、Task、Git、Windows OpenSSH、MSVC 14.44、Windows SDK 10.0.22621 和 Vulkan 头文件。编译路径见 m4-compile.ps1。只在受控目录使用本地构建的脚本和 SDK 工具。已有正常 AMD 绑定时无需重装。

~~~powershell
task drivers:radeon:compile
task drivers:radeon:lab -- prepare
task drivers:radeon:lab -- install
# 记录安装日志并正常重启，等待 SSH 恢复
task drivers:radeon:lab -- audit
task drivers:radeon:verify
task drivers:radeon:lab -- clean
~~~

本次安装按相同步骤逐项运行，随后封装为 Task。编译、audit、verify、clean 入口均已测试，未为测试封装重复安装。verify 只读本地证据。clean 只删除本轮远端暂存文件。报告目录用 task drivers:radeon:verify -- -Root evidence/m4 复查。

回滚前使用 pnputil /enum-drivers 核对原 INF、Core M4 Lab 和实例。仅在编号仍对应本轮 AMD 包时，从管理员本地控制台执行 pnputil /delete-driver oem15.inf /uninstall，正常重启后检查 BasicDisplay 和 NVIDIA 绑定。若系统不能正常启动，在 WinRE 确认系统盘符，使用 DISM /Image:D:\ /Get-Drivers 核对后仅移除相应的新增包。不要删除微软或 NVIDIA 包。若信任清理遭意外中断，按 lab.cer 指纹核查 LocalMachine Root 与 TrustedPublisher，删除本轮临时证书。未实际执行卸载恢复。
