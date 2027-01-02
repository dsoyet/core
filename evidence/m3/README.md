# M3 · Windows Server 2025 真机驱动实验

2027-01-02，AMD64 Datacenter 26100。初始均为 Code 28，无绑定。两台主机各重启两次。终检无 PnP 错误，SSH、原 Realtek 和 Wi-Fi 均正常。驱动安装和加载可复现，网络业务验收仍需对端。仅用于这两台实验机，未接入默认 ISO。

|顺序|目标与匹配 ID|绑定及版本|重启后证据|功能结论|
|---|---|---|---|---|
|1|.3 ACPI\ELAN06FA|oem13.inf 10.0.26100.7309|hidi2c Running，事件 410 记录 489，四个 HID 子设备均正常|用户确认触控板正常，未逐项记录手势或登录界面|
|2|.2 BTH\MS_BTHPAN|oem23.inf 10.0.26100.33822|BthPan Running，410 记录 491|接口已枚举，Disconnected|
|2|.3 BTH\MS_BTHPAN|oem14.inf 10.0.26100.33822|BthPan Running，410 记录 501|接口已枚举，Disconnected|
|3|.2 PCI\VEN_8086&DEV_125C&SUBSYS_00008086|oem24.inf 2.1.5.12|e2fnexpress Running，410 记录 495|Ethernet 2 支持 2.5 Gbps Full Duplex，自动协商，实测未连接，0 bps|

两机没有枚举到 NAP 服务 0x1116。接口显示的 3 Mbps 不是蓝牙吞吐。I226-V 未与 2.5G 对端建立载波。实际传输测试须接入相应对端，核对源接口、地址、路由、双向传输校验和与字节增量，在重启后重复。不得将现用 Realtek 网络流量计入。事件以 RecordId 排序，系统时钟有跳变，不能用跨机时间差估算启动时长。

## 安全与恢复

沿用 M2 的 Server 2025 安装索引 4 和 Intel 31.3 W11 文件。原 SYS、Intel 消息 DLL 不变。Microsoft 设备使用 M2 模型段并收窄触控板 ID，Intel 仅保留目标 SUBSYS 映射。Provider 标为 Core M3 Lab。安装器使用单独的 SHA-256 CAT，构建机为每种驱动创建一次性代码签名证书，签完即删除私钥。目标机临时将公钥证书加入 LocalMachine Root 和 TrustedPublisher，PnPUtil 完成后立即删除，之后才重启。此窗口会临时扩大信任范围，只使用自己刚构建的包，不接受外部 lab.cer。若安装中断，在控制台按本次 lab.cer 指纹核查两个存储，仅删除该实验指纹，验证为空后再继续。

最终系统上，派生 INF 包均显示 Win32_PnPSignedDriver.IsSigned=False，原始 SYS 均为 Valid 且 SHA-256 与 M2 一致。此方案没有取得 Microsoft 对修改后包的签名。重新暂存、系统升级、驱动更新或安全策略变更可能改变结果，不能直接把旧 CAT 作为可重新安装的受信包。Secure Boot 原本关闭且保持关闭，VBS=0，CI=2。BCD 当前项与安装前无差异，无测试签名、完整性检查禁用或启动调试标志。未修改启动策略。最终无实验根证书或发布者信任，未发现本次启动相关代码完整性警告或错误。WinRE 启用。临时文件夹已逐文件校验清理。没有执行破坏性回滚测试。

本地管理员控制台先用 pnputil /enum-drivers 和 pnputil /enum-devices /instanceid "<实例 ID>" /drivers 核对 Provider、原始 INF 和当前 oem 编号，确认没有其他使用者。仅对本轮新增包逐个运行 pnputil /delete-driver oemNN.inf /uninstall，禁止按表盲删或使用 /force。预期回到 Code 28。需要删除多项时按安装逆序。若无法正常启动，在 WinRE 确认 Windows 卷盘符，例如 D，再用 dism /Image:D:\ /Get-Drivers 复核，仅对相应新增项执行 dism /Image:D:\ /Remove-Driver /Driver:oemNN.inf。保留微软内置包和 Realtek 管理链路。

## 复现

使用管理员 SSH、公钥访问、PowerShell 7、Task、Windows SDK x64 MakeCat 和 SignTool。先按 evidence/m2/README.md 复原 dist/m2 输入。目录需由操作员独占。脚本钉住本次 INF 哈希。重新生成的 CAT 与证书自然不同。已有正常绑定会被拒绝。示例中的 SDK 路径按本机调整。

~~~powershell
task drivers:lab:build -- hidi2c -Sdk D:/sdk/x64
task drivers:lab:deploy -- hidi2c 3
~~~

确认日志列出目标实例、Exit=0 和 Removed temporary trust。一次只做一种驱动。通过系统正常重启，重新连接后执行 task drivers:lab:test -- 3 elan。接着构建 bthpan 一次，分别部署到 2 和 3，各重启并使用 pan 标签采集。最后构建 e2fn，部署到 2，重启。部署脚本本身不触发重启。保留每个节点和驱动的基线目录至验收完成。

~~~powershell
task drivers:lab:test -- 2 final
task drivers:lab:test -- 3 final
task drivers:lab:verify
task drivers:lab:clean -- e2fn 2
task drivers:lab:clean -- bthpan 2
task drivers:lab:clean -- bthpan 3
task drivers:lab:clean -- hidi2c 3
~~~

verify 使用本地 final JSON 和部署日志核对本批次基线、启动事件、实际绑定及原版 SYS。只代表驱动和安全状态。clean 将安装前记录下载到 dist/m3 并仅删除哈希匹配的远端暂存文件，不卸载驱动。交付包不含私钥、镜像或厂商二进制文件。
