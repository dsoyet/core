# Windows Server 2025 客体纯文本剪贴板

在 x64 Windows 上用 Rust MSVC 工具链从仓库根目录运行 `task v211:clip-win`，取 `dist/clip-win/release/clip-win.exe`。只需此文件。宿主为目标虚拟机启用 `qemu-vdagent,clipboard=on,mouse=off` 和名为 `com.redhat.spice.0` 的 VirtIO Serial 端口。

## 安装与启动

1. 在客体确认已安装 VirtIO Serial Driver。有 `100.101.104.28500` 时可跳过驱动安装。缺少驱动时，从签名的 [virtio-win](https://github.com/virtio-win/virtio-win-pkg-scripts/blob/master/README.md) 介质中选择 Server 2025 x64 的 `vioserial` 目录，在该目录的管理员 PowerShell 中执行 `pnputil /add-driver .\vioser.inf /install`。不要同时运行其他占用此端口的 Agent。
   原盘已有自动启动的 spice-agent，其 vdservice 在登录前就会打开同一端口。若 `Get-Service spice-agent` 确认使用该服务，先在客体管理员 PowerShell 执行 `Set-Service spice-agent -StartupType Manual` 和 `Stop-Service spice-agent`。不删除旧程序或显示驱动。卸载本客户端后如需恢复原服务，按原启动类型设置并启动。
2. 将程序传入客体，核对两端 `Get-FileHash`。以内置 Administrator 登录客体控制台，在管理员 PowerShell 中执行以下一次性安装命令。保留 Program Files 的默认访问权限。

```powershell
$exe = 'C:\Program Files\clip-win.exe'
Copy-Item -LiteralPath .\clip-win.exe -Destination $exe -ErrorAction Stop
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $sid
$principal = New-ScheduledTaskPrincipal -UserId $sid -LogonType Interactive -RunLevel Highest
$action = New-ScheduledTaskAction -Execute $exe
Register-ScheduledTask -TaskName Clip-Win -Action $action -Trigger $trigger -Principal $principal -ErrorAction Stop
Start-ScheduledTask -TaskName Clip-Win
```

3. 最后一条命令让当前会话立即启用共享。以后该用户登录控制台时自动启动，无需手动提权。任务的[登录触发器](https://learn.microsoft.com/en-us/windows/win32/taskschd/logontrigger-userid)和运行身份绑定同一用户 SID，使用现有交互令牌，不保存密码。最高权限仅用于启动指定路径的程序并交接端口。启动器退出后，任务恢复就绪，受限子进程继续运行。用 `Get-Process -Name clip-win` 确认进程后再复制。短暂断连和解锁后重新协商。

## 停用与卸载

在同一用户的管理员 PowerShell 中停用自动启动并停止当前会话的客户端。

```powershell
Disable-ScheduledTask -TaskName Clip-Win
$session = (Get-Process -Id $PID).SessionId
Get-Process -Name clip-win -ErrorAction SilentlyContinue |
    Where-Object { $_.SessionId -eq $session -and $_.Path -eq 'C:\Program Files\clip-win.exe' } |
    Stop-Process
```

重新启用时执行 `Enable-ScheduledTask -TaskName Clip-Win`。若需立即启动，或移除并重新添加设备后需重连，执行 `Start-ScheduledTask -TaskName Clip-Win`。

彻底卸载时，先按上面的步骤停用并停止客户端，再删除任务和程序，保留 VirtIO Serial 驱动。

```powershell
Unregister-ScheduledTask -TaskName Clip-Win -Confirm:$false -ErrorAction Stop
Remove-Item -LiteralPath 'C:\Program Files\clip-win.exe'
```

## 权限及范围

[驱动的端口创建代码](https://github.com/virtio-win/kvm-guest-drivers-windows/blob/master/vioserial/sys/Port.c#L298-L312) 为每个端口设置独占访问，默认仅允许 SYSTEM 与管理员打开。普通账户无法单独打开此驱动的默认端口。由当前控制台管理员启动时，启动器只打开 `\\.\Global\com.redhat.spice.0`，将唯一的设备句柄交给同一用户的[受限进程](https://learn.microsoft.com/en-us/windows/win32/api/securitybaseapi/nf-securitybaseapi-createrestrictedtoken)，随即退出。子进程检查中等完整性、管理员组不可用、端口身份和当前控制台的 Default 输入桌面。仅此进程处理协议与剪贴板。程序不改设备权限，不安装服务，不监听网络，不记录剪贴板内容。

[官方 Windows Agent 0.10.0](https://www.spice-space.org/download/windows/vdagent/vdagent-win-0.10.0/) 的 `vdagent.cpp` 支持直接打开端口，但也会切换到输入桌面（包括 Winlogon）并注册所有会话通知。此客户端只处理[按需剪贴板协议](https://spice.pages.freedesktop.org/spice-space/agent-protocol.html)的选择区 0 和 UTF-8 纯文本。离开活动控制台或切到安全桌面时暂停共享。启动和恢复时不会主动上传已有客体内容。每条 UTF-8 文本最多 1,048,548 字节。
