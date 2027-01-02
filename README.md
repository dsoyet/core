# core

## V2.12.2 · 桌面推荐 USB Tablet

CS64 的 Windows Server 2025 日常桌面使用 `2025-clipboard.cfg`。在 `system.qcow2` 所在目录运行以下命令。不要同时启动两个使用同一系统盘的实例。

```powershell
qemu-system-x86_64.exe -readconfig 2025-clipboard.cfg -nodefaults -cpu host
```

该文件已在现有设备之后追加以下两段。在其他虚拟机上也可按需添加。已有 xHCI 时复用其总线，只添加 Tablet。剪贴板通道中的 `mouse = "off"` 保持不变。

```ini
[device "xhci"]
  driver = "qemu-xhci"

[device "tablet"]
  driver = "usb-tablet"
  bus = "xhci.0"
```

Windows Server 2025 使用微软自带的 USBXHCI、HidUsb 和 mouhid 驱动。模拟 Tablet 无需直通物理设备或安装宿主 USB 驱动。QEMU 不会自行添加控制器或改动旧虚拟机的 PCI 拓扑。

| 操作 | USB Tablet 绝对坐标 | PS/2 相对坐标 |
| --- | --- | --- |
| 进入图像 | 直接定位，.8 起未激活窗口也可悬停，键盘焦点留在宿主 | 首次左击捕获，客体保留自己的指针位置 |
| 点击和移动 | 首击直接命中，按实际图像映射，黑边不接收点击 | Raw Input 传递位移，客体决定加速度，后续点击作用于客体热点 |
| 离开图像 | 自由移出，拖动期间临时捕获，松开最后一个按钮后释放 | Ctrl+Alt 释放，默认窗口模式还可沿客体边缘向外移出 |

**PS/2 兼容配置**　保留原 `2025.cfg`，无需添加 USB 设备。该配置也未启用文本共享。需要连续相对移动的游戏或应用可用 `-display win32-vulkan,seamless=off` 关闭自动越界释放。两种设备共存时，在 QEMU 监视器用 `info mice` 查看当前设备和编号，松开按键后用 `mouse_set 编号` 切换。

```powershell
qemu-system-x86_64.exe -readconfig 2025.cfg -nodefaults -cpu host
```

### 漂移原因与版本差异

在 .7 上将客体光标留在 1024×768 的底边 (512,767)，切到 PS/2 后从宿主 (612,524) 捕获。首个横向位移仅为 (-3,0)，客体实际移至 (510,767)。Win32 后端收到光标反馈后用 `ClipCursor` 将宿主热点移到了 (610,907)，正好是客户区原点 (100,140) 加客体位置。**静止捕获正常，首动仍会显露客体原来的位置**。这次复现没有额外纵向输入，反馈也与客体实测一致。PS/2 仍按真实热点显示，不能保证首动时与捕获点重合。

.7 加入 Tablet 后，前台首击和移动已经正常。未激活窗口的移入会被焦点检查拦截，直到点击才定位。[QEMU 11.2.0.8](https://github.com/dsoyet/winq-emu-qemu/releases/tag/v11.2.0-win32-vulkan.8) 在 [Win32 Vulkan 鼠标处理](https://github.com/dsoyet/winq-emu-qemu/commit/dfe0eacb72768641ed715d939494bf73141d0478) 中允许无按键的绝对移动在激活前更新位置和形状。按钮、拖拽、滚轮和键盘仍受焦点约束。沿用原有可见图像映射和 QEMU Input Core，绝对模式不固定或重定位宿主光标。

### CS64 验收

Windows 11，2560×1600，175%（168 DPI），WHPX、CPU host 和 Venera 0.2.5.193。.7 与 .8 均从原盘正常启动，未进入 Recovery。`query-mice` 确认 QEMU HID Tablet 的 `current` 和 `absolute` 都为 true。以下为 .8 实测。宿主通过 Win32 `mouse_event` 移动和点击，客体窗口探针核对按下、松开、系统光标与移动轨迹。QMP 仅查询状态、切换设备和确认关机。

- 客体先停在底边 (960,1199)。宿主其他窗口保持焦点，移入时十字光标图像原点 (457,578) 加热点 (23,22) 对应客体 (480,600)。移回中心变为箭头，未见双指针。宿主 (1104,784) 首击命中 (960,600)，松键后立即连续移动七次，宿主到 (1077,766)，客体到 (933,582)，全程无跳边。
- 1920×1200 画面反复从四边进出，左右上下分别命中 (8,600)、(1910,600)、(960,8)、(960,1190)。点击位置与客体系统光标一致，与预期目标相差至多 1 个客体像素。拖出右边后在 (1919,609) 收到松键，宿主捕获已释放。
- 客体改为 1024×768 后普通窗口客户区同步调整。最大化时实际图像 1968×1476，全屏时 2133×1600。两种状态的黑边点击均无客体事件，恢复后宿主 (656,568) 命中 (512,384)。
- 运行时切换 PS/2 后首击只捕获，单次 (-3,0) 仅有对应的一组相对事件。后续点击命中 (510,384)。Ctrl+Alt 释放后探针确认 Ctrl、Alt、Shift 和左键均松开，切回 Tablet 定位正常。原生 EDIT 文本往返逐字校验通过。恢复 1920×1200，清理探针后收到 `guest-shutdown`。
- 复用 Buildroot M8 单次启动，仅有默认 PS/2。Wayland 客户端收到 A 键和鼠标移动，Ctrl+Alt 释放，正常关机退出码 0。Windows 的中断向量 0 及 M8 的 WHPX 00002095 警告仍存在。

隔离 Scoop 安装核对 89 个文件、三个可执行文件及 usb-host，19 个 DLL 与 .7 一致。沿用 virglrenderer 9a317a2。Windows x86_64 ZIP 的 SHA-256 为 `380ca6a7068d5eccb7572905d7920d74370b89d168295516ce901964189fc873`。

## V2.12.1 · 首次鼠标捕获

[QEMU 11.2.0.7 运行包、校验值和源码](https://github.com/dsoyet/winq-emu-qemu/releases/tag/v11.2.0-win32-vulkan.7) 修复了相对模式在静止捕获时按旧热点定位的问题。首次移动的行为见上方 V2.12.2。已安装 `dev/qemu` 时，先关闭虚拟机，升级后在系统盘目录沿用原命令。

```powershell
scoop update
scoop update qemu -g
qemu-system-x86_64.exe -readconfig 2025-clipboard.cfg -nodefaults -cpu host
```

默认 PS/2 下，第一次点击只捕获鼠标。宿主光标停在捕获点，客体光标可能暂时不可见。移动鼠标后，按客体反馈显示实际热点，后续点击落在该热点。Ctrl+Alt 手动释放后需再点一次。无缝移出后，移回前台画面即可自动捕获。

**定位与修复**　.6 在捕获时清除了越界跟踪标记，`wv_reclip()` 仍按缓存中的可见光标位置调用 `ClipCursor`。客体停在右缘时，从画面中心点击，宿主横坐标由 1060 变为 2019，客体未移动。[QEMU b4cbc5023](https://github.com/dsoyet/winq-emu-qemu/commit/b4cbc5023018ce0d4a21f39dc58c4645b798eeda) 分开记录宿主捕获点与客体热点，过滤旧输入与宿主定位产生的移动。只有本次捕获的相对移动送达输入核心后，才使用新收到的有效热点定位并判断后续越界，不注入补偿位移。

**CS64 验收**　Windows Server 2025 原盘，175% DPI。登录前宿主光标和登录后首次捕获的坐标均为 (1291,1163)。手动释放后将客体光标置于 (1919,600)，从中心点击捕获，180 次采样均为 (1104,784)。客体光标保持原位，探针未收到点击。向左移动后，客体报告 (1888,600)，宿主跟随至 (2032,784)。无缝移出、重入、Ctrl+Alt 释放和再次点击捕获通过。

| 客体分辨率 | 宿主热点 | 客体点击与系统光标 | 探针结果 |
| --- | --- | --- | --- |
| 1920×1200 | (1103,784) | (959,600) | 命中中心目标 |
| 1024×768 | (654,568) | (510,384) | 命中中心目标 |

客户区左上角保持 (144,184)。退出探针时恢复原分辨率。原生 EDIT 双向粘贴合成文本并逐字校验通过，清理探针后 QMP 确认客体正常关机。Scoop 隔离安装核对了 89 个文件、三个可执行文件及 usb-host。19 个 DLL 与 .6 一致，沿用 virglrenderer 9a317a2。ZIP SHA-256 为 `da95d092c40acd7d4e5b392e52fd024bac15ef22a863e290450ea966dd6ceb2a`。

## V2.12 · 原生 Vulkan 动态分辨率

[QEMU 11.2.0.6](https://github.com/dsoyet/winq-emu-qemu/releases/tag/v11.2.0-win32-vulkan.6) 起默认按客体分辨率调整窗口。

要切换模式，可在启动命令末尾加一项。已有 `-display` 时，将 `resize` 和 `seamless`、`auto-recapture` 等选项写在同一项内。运行 `qemu-system-x86_64.exe -help` 可查看参数。

| 显示参数 | 客体改变分辨率时 | 用户调整窗口时 |
| --- | --- | --- |
| `-display win32-vulkan,resize=guest`（默认） | 普通窗口客户区匹配可见像素，超出工作区时等比缩小 | 保留手动大小，直到客体分辨率再次变化 |
| `-display win32-vulkan,resize=host` | 保留窗口大小 | 通过 QemuUIInfo 提交客户区物理宽高，由客体驱动决定是否切换 |
| `-display win32-vulkan,resize=fixed` | 保留窗口大小 | 只缩放图像，不发送尺寸请求 |

Guest 模式在帧成功呈现后比较可见宽高，忽略占位图、纹理容量和重复尺寸，用 100 毫秒合并短暂变化。最大化、最小化或全屏期间不改变窗口状态，返回普通窗口后再适配。窗口尽量保留位置，按当前 DPI 实测标题栏和边框，客户区直接使用物理像素。三种模式均保持画面宽高比，沿用黑边、光标热点和鼠标映射。Host 模式下驱动未接受尺寸时仍可正常缩放，无需安装分辨率代理。

### CS64 验收

Windows Server 2025 原盘单次启动，Venera 0.2.5.193、WHPX 和 CPU host。通过交互桌面的 EnumDisplaySettings 和 ChangeDisplaySettings 临时切换并回读模式。用宿主 GetClientRect 测量，普通窗口客户区左上角始终为 (276,316)。全程使用同一 HWND。

| 客体实际分辨率 | 宿主客户区（物理像素） | 窗口状态 |
| --- | --- | --- |
| 800×600 | 800×600 | 普通 |
| 1280×720 | 1280×720 | 普通 |
| 1920×1080 | 1920×1080 | 普通 |
| 1024×768 | 2560×1476 → 1024×768 | 最大化时切换，再恢复 |
| 1280×800 | 2560×1600 → 1280×800 | 全屏时切换，再退出全屏，最小化恢复后尺寸不变 |

1920×1080 时，宿主热点 (1237,857) 对应客体点击与系统光标 (961,541)，命中中心目标。客体到达 (1919,707) 后继续右移解除捕获，移回图像恢复捕获，Ctrl+Alt 可手动释放。复用 Clip-Win 和原生 EDIT，宿主复制合成文本，客体粘贴、校验并插入标记再复制，宿主粘贴逐字比对通过。恢复启动时的 1280×800，清理临时程序与任务后正常关机。启动时仍有已知中断向量 0 警告。

在 2560×1600、175%（168 DPI）的交互桌面上，运行 `task v212:resize -- <qemu-system-x86_64.exe 路径>` 可复测三种模式。测试用 QMP / HMP 控制暂停的无盘 VirtIO VGA，独立读取 Win32 客户区并检查通知记录。Guest 下 800×600 匹配，手动改为 960×700 后重复同一分辨率仍保持，切至 2560×1600 后缩为 2323×1452。Host 仅提交 936×576 和 960×700，Fixed 无通知，两者均未因 VGA 模式变化调整窗口。未在运行中的 Venera 或 Niri 上验证 Host 请求能否被接受。

Buildroot M8 单次启动，Niri 的 Virtual-1 从 1280×800 切至 1024×768，客户区同步从 1280×800 变为 1024×768，左上角保持 (24,70)。复用 V2.10 修正的 Vulkan 探针，Venus 在 RTX 4080 Laptop 上完成读回，应用交换链从 767×768 重建为 608×736。切换前后宿主实屏均记录到上下半区颜色交替。Wayland 客户端收到了 A 键和鼠标移动，未记录额外测试的按钮按下事件。系统正常关机，QEMU 退出码 0。仍有已知 WHPX 00002095 警告。

发行包基于 [QEMU 09bd07bb3](https://github.com/dsoyet/winq-emu-qemu/commit/09bd07bb38a78aad33761f431d5bd0365a9ab63b)，沿用 [virglrenderer 9a317a2](https://github.com/dsoyet/winq-emu-virglrenderer/commit/9a317a2718181d46a54cbb5544f87d5b1a2ec184)。ZIP 的 SHA-256 为 `2f68935b868d8f1094224fdeb725994aec57c3d652822addf3cfa0ee9137570c`。Scoop 隔离安装验证了三个可执行文件、usb-host 和 89 项包内容，19 个 DLL 与 .5 一致，无 SDL、GTK 或 SPICE Server 依赖。

## V2.11 · 可选纯文本共享和无缝鼠标

[QEMU 11.2.0.5 运行包、校验值及源码](https://github.com/dsoyet/winq-emu-qemu/releases/tag/v11.2.0-win32-vulkan.5) 使用 [QEMU 54641134f](https://github.com/dsoyet/winq-emu-qemu/commit/54641134f61f5869b6b7116bc60b0cdd4c3174a8)、virglrenderer 9a317a2 和可选的 [M8 客户端](https://github.com/dsoyet/buildroot/commit/6b1fd3436e39ad6a834e3ed462c552a716538729)。运行包 SHA-256 为 `0f97f8c9e23b08f28d88d4365b0b45cd64ea44946a58a35a10a296f1fa1c3606`。客体客户端独立构建。已安装 dev/qemu 时，关闭虚拟机后执行以下命令。

```powershell
scoop update
scoop update qemu -g
```

仅在可信虚拟机中启用。共享期间客体能读取当前和后续复制的宿主文本，宿主也能读取客体复制的文本。只同步普通剪贴板的 Unicode 纯文本，Windows 使用 CRLF，Wayland 使用 LF。单条 UTF-8 文本上限为 1 MiB 减 28 字节。应用自身的剪贴板历史仍由应用管理。

### 启用共享

Windows 客体先停止占用端口的旧 spice-agent，避免它在登录前连接。再在现有 cfg 末尾追加以下三段。保留原 GPU、磁盘、默认 PS/2 和启动命令。交互式 win32-vulkan 在客体协商成功后注册宿主 Peer，无需另加显示开关。未添加这些段时默认关闭。临时停用可将 `clipboard` 设为 `"off"`，同时停用客体客户端。`mouse` 保持 `"off"`，避免改变输入设备。

```ini
[device "virtio-serial"]
  driver = "virtio-serial-pci"

[chardev "vdagent"]
  backend = "qemu-vdagent"
  clipboard = "on"
  mouse = "off"

[device "vdagent-port"]
  driver = "virtserialport"
  chardev = "vdagent"
  name = "com.redhat.spice.0"
```

```powershell
qemu-system-x86_64.exe -readconfig 2025.cfg -nodefaults -cpu host
```

**Windows Server 2025**　原盘已有 VirtIO Serial 100.101.104.28500。若已有 `spice-agent`，先按[安装说明](guest/clip-win/README.md)停止旧服务，避免争用独占端口。在 Core 根目录运行 `task v211:clip-win`，单独传入 `dist/clip-win/release/clip-win.exe`，在客体复制到 Program Files 并按说明注册当前登录用户的 Clip-Win 任务。驱动只允许 SYSTEM 或管理员打开端口。登录时短暂提权的启动器只交接指定设备句柄，常驻进程移除管理员权限并以中等完整性运行。仅适用于当前控制台用户，锁屏、切到安全桌面或其他会话时暂停。不要安装完整 SPICE 图形组件。

**Buildroot M8**　在 [Buildroot](https://github.com/dsoyet/buildroot) 根目录执行 `task m8:clipboard`，仅用 7945HX 上的 Rust 与 M5.1 SDK 构建该组件。也可在已启动的原 buildroot smolvm 上执行 `task m8:clipboard -- --local`。本次默认 SSH 地址不可达，使用了后一条路径。仅为启用共享的 QEMU 配置追加 `-drive file=clipboard.ext2,format=raw,if=virtio,readonly=on`，文件来自 `dist/m8-clipboard/`。在 M8 的 root 串口 Nushell 执行下列命令。示例为第五块盘，其他布局按实际盘符调整。

```nu
mkdir /run/clip
^mount -t ext2 -o ro /dev/vde /run/clip
^sh /run/clip/start.sh
^systemctl status m8-clipboard --no-pager
```

启动脚本仅写入本次启动的 /run。udev 将指定端口以 0600 交给 desktop，systemd 随 Niri 启动该用户的客户端。使用 ext-data-control-v1，独立于 X11 和传统 SPICE 桌面组件。物理机和原 M8 镜像不变。

### 鼠标

窗口内首次单击捕获，客体上报可见光标到达图像边缘后继续向外移动即可释放。重新深入前台图像 4 个物理像素可自动捕获。手动 Ctrl+Alt 释放或失焦后需重新点击。拖动、全屏和缺少可靠光标位置时保留捕获，用 Ctrl+Alt 释放。Alt+Enter 进出全屏。绝对设备按实际图像映射，无需手动释放。

- `-display win32-vulkan,auto-recapture=off` 关闭自动重新捕获。
- `-display win32-vulkan,seamless=off` 保留传统无限相对移动，适用于窗口游戏。

### 必要验收

在 CS64 使用隔离的 Scoop 全局目录安装发行包，包内 89 项与验收版本逐项一致。ZIP 18,619,818 字节，比 .4 增加 14,666 字节。运行包沿用原有 QEMU 核心 GLib 和 19 个 DLL，新增编译期 spice-protocol 0.14.5，无 SDL、GTK、SPICE Server 或 Viewer。usb-host 可用。Windows 和 M8 分别以原盘和临时只读工具盘验证配置。

M8 的 Niri 会话中，m8-clipboard 以 desktop 运行。关闭 Zed 首次设置页后，在空白编辑器粘贴含中文、Emoji 和多行代码的合成文本，加入标记后全选复制，宿主原生 EDIT 粘贴并逐字比对通过。软件光标无可靠位置反馈，实测抓取及 Ctrl+Alt 释放。Venus 使用 RTX 4080 Laptop GPU，Vulkan 读回和宿主实屏上下半区颜色交替通过，正常关机。仍有历史 WHPX 00002095 警告。

Windows 已核实 Venera 0.2.5.193 和 VirtIO Serial 正常加载。原有 spice-agent 已停止并改为手动，未卸载任何驱动。登录界面下实测 168 DPI，1920×1200 的客体报告光标图像原点从 (-3,-3) 到 (1916,1196)。计入热点后，窗口模式向右越界可解除裁剪，回到前台图像自动重新捕获，向左移动正常。全屏继续向右移动仍捕获，恢复原窗口后 Ctrl+Alt 正常释放。

在 Server 2025 控制台登录后，Clip-Win 任务自动启动。宿主原生 EDIT 复制含中文、Emoji 和多行代码的合成文本，客体 EDIT 实际粘贴并逐字校验，插入标记再复制，宿主 EDIT 粘贴并逐字校验。停止客户端并重新启动登录任务，确认新进程和串口重新连接，使用另一组合成文本重复双向粘贴，两轮均通过。

登录后 168 DPI 下客户区为 936×576，1920×1200 画面等比显示。宿主 (794,642) 对应客体点击及系统光标 (973,589)，命中中心目标。客体到达 (1919,589) 后向右继续移动解除捕获，进入图像恢复捕获。全屏与窗口往返、Ctrl+Alt 释放及客体正常关机通过。

CS64 保留原 2025.cfg 供旧版使用。升级后，在 system.qcow2 所在目录用下列命令启动已配置共享的虚拟机。若希望沿用原命令，可将上述三段追加到 2025.cfg。

```powershell
qemu-system-x86_64.exe -readconfig 2025-clipboard.cfg -nodefaults -cpu host
```

## V2.10 · 原生 Win32 Vulkan 桌面

[QEMU 11.2.0.4 运行包、校验值与源码](https://github.com/dsoyet/winq-emu-qemu/releases/tag/v11.2.0-win32-vulkan.4) 使用 [QEMU 1df015abf](https://github.com/dsoyet/winq-emu-qemu/commit/1df015abf4f15e481995e35b88cd748298f8b8cc) 和原版次的 virglrenderer 9a317a2。ZIP SHA-256 为 `c300dbbed21f99106c3cb7fa655b91e0720d2e49613a1d3b306d73633ef427d0`。已全局安装 dev/qemu 时，在客体正常关机后升级。原配置和启动命令不变。

```powershell
scoop update
scoop update qemu -g
qemu-system-x86_64.exe -readconfig 2025.cfg -nodefaults -cpu host
```

默认 PS/2 鼠标在图像内第一次左击时捕获，这一击不传给客体。单独按下并松开 **Ctrl+Alt** 释放。失焦、最小化或暂停后需重新点击捕获。**Ctrl+Alt+End** 向客体发送 Ctrl+Alt+Delete，**Alt+Enter** 切换全屏，Alt+Tab 切换宿主应用。窗口关闭按钮请求客体电源关机，客体电源策略可以忽略请求。此时请在客体内正常关机。

### SDL 与原生后端对照

基线为 [QEMU 806560635 的 UI 源码](https://github.com/dsoyet/winq-emu-qemu/tree/806560635022f7fb46952065d3649151079dccad/ui) 中的 sdl2、sdl2-input、sdl2-gl、input、console、win32-vulkan 及 [UI 接口](https://github.com/dsoyet/winq-emu-qemu/tree/806560635022f7fb46952065d3649151079dccad/include/ui)，并对照 [SDL 2.32.10 Windows 实现](https://github.com/libsdl-org/SDL/tree/release-2.32.10/src/video/windows) 中的 mouse、keyboard、events、window 和 video。

| 功能 | SDL 参考与 .3 差异 | V2.10 处理 |
| --- | --- | --- |
| 相对指针 | SDL 首击捕获，.3 窗口前台即转发 Raw Input | 已补齐。仅捕获时注册，释放时注销。保留原始绝对数据包差分和注册失败时的回中路径 |
| 绝对指针与热切换 | SDL 监听设备，.3 每次查询并使用整个客户区 | 已补齐。模式通知唤醒主循环，按图像闭区间换算，黑边不触发新点击 |
| 客体光标 | SDL 两个 DCL 光标回调在 .3 缺失 | 已补齐。复制形状，缩放热点，按客体反馈定位相对模式光标，客体软件绘制时隐藏宿主指针 |
| 按钮、拖动与滚轮 | .3 三键，已有双轴滚轮余量累计 | 增加侧键、独立捕获状态和拖出边缘释放，沿用滚轮处理 |
| 键盘 | SDL 用 USB 扫描码及 QKbdState，.3 用 Win32 扫描码，只有少量特键例外 | 保留 QKbdState。补齐左右与扩展键、AltGr、PrintScreen、Pause、NumLock、高编号功能键、重复及上述快捷键 |
| 生命周期 | SDL 处理焦点、曝光、缩放与关闭，.3 已有全屏还原和基本焦点清理 | 增加跨屏全屏对齐、最小化降频、恢复重绘和关机请求。暂停恢复及队列溢出清理两端状态 |
| DPI、显示与输入 | .3 已在窗口和呈现线程请求 PMv2，图像拉伸且无尺寸通知 | 统一使用物理像素和等比图像矩形，按需清黑边，处理交换链失效，通过 QemuUIInfo 合并通知。是否切换分辨率由客体决定 |
| 线程边界 | SDL 在主线程处理事件，.3 已有独立 HWND、FIFO 和 EventNotifier | 保留单生产者队列。窗口线程负责 Win32，主循环负责设备输入，尺寸单独传递，光标快照异步合并 |
| 其他功能 | SDL 可切换控制台、调整缩放、管理多个窗口，部分平台支持 DMA-BUF | 本轮不实现控制台切换、多虚拟显示器、菜单、手动缩放快捷键、剪贴板和拖放。Linux 宿主 DMA-BUF 接口不适用于 Win32 |

在 Core 构建目录执行 `task v210:probe`，将 `dist/v210/pointer.exe` 放入客体可写目录并从交互桌面运行。三个方块中心位于屏幕两轴的 1/4、1/2、3/4 处，命中变绿。工作目录下的 `pointer.txt` 记录屏幕、移动、点击消息、系统光标和目标编号。A 测试 Ctrl 和 Shift，Esc 退出，三分钟自动关闭。相对模式按移动与客体命中验收，宿主光标可固定在捕获点。绝对模式按宿主图像内位置与客体命中验收。

### CS64 验收 · 2026-12-30

原始 2025.cfg，WHPX host，Windows Server 2025 26100，Venera 0.2.5.193 正常。宿主 2560×1600、168 DPI，客体 936×576、96 DPI。下表是相对模式下点击前的宿主热点，图像为屏幕左上角及宽高。每行客体点击消息和 GetCursorPos 完全相同。宿主的相对移动经客体加速后，按客体反馈显示热点。缩放后的图像留黑符合预期。

| 状态 | 宿主热点 | 实际图像 | 客体坐标 | 命中 |
| --- | --- | --- | --- | --- |
| 初始 | 621,464 | 144,184 · 936×576 | 477,280 | 中 |
| 调整尺寸 | 357,397 | 82,226 · 1116×687 | 231,143 | 左上 |
| 最大化 | 1886,1148 | 81,40 · 2398×1476 | 704,432 | 右下 |
| 全屏 | 1270,795 | 0,12 · 2560×1575 | 464,286 | 中 |
| 还原、Alt+Tab 返回再捕获 | 357,395 | 82,226 · 1116×687 | 231,142 | 左上 |

窗口实屏显示命中变绿，图像中无第二个指针。Win32 光标可见，缩放后位图 76×76，215 个非透明像素。Ctrl+Alt、Alt+Tab、暂停及最小化均解除裁剪，恢复后重新捕获和移动正常。A、Ctrl+A、Shift+A 记录符合预期。关闭窗口后客体记录正常关机事件 13，QEMU 退出码 0。另用实际 C 变换及 Input Core 缩放函数验证 100%、125%、150%、175%、200% 共八组几何，中心误差至多一个客体像素。未实测跨物理显示器。

**Recovery 调查**　关机后按原配置末尾追加用户的 qemu-xhci 和 usb-tablet 两节，未更改原文件。QMP 与客体均确认 GPU、系统盘、网卡保留 00:01.0、02.0、03.0，xHCI 位于 04.0。Windows 正常启动，USBXHCI、USBHUB3 均运行，xHCI 驱动 10.0.26100.34029，HID 0627:0001 与 Venera 正常。两次启动都有已有的中断向量 0 警告。12 月 28 日 PnP 事件 410 也记录该控制器和 Tablet 成功启动。此前的 41、6008 说明非正常关机，不能证明具体原因。此次未复现，无法确认先前画面属于 WinRE 还是引导错误，未单独重启控制器或修改安全设置。

**绝对模式**　同一探针，宿主 168 DPI。初始窗口 (378,328)、调整尺寸后 (640,570)、最大化 (1881,1148) 分别命中客体 (234,144)、(468,288)、(702,432)，均与目标中心和系统光标一致。运行中通过 HMP 从 Tablet 切至 PS/2，首击捕获后负向移动有效，再切回 Tablet 自动解除裁剪。恢复窗口后 (361,398) 精确命中 (234,144)。客体正常关机。用户原配置未变。

**M8 与发布包**　隔离 Scoop 全局安装启动 WHPX。Niri 显示 Zed 与 Vulkan，Venus 使用 RTX 4080 Laptop，记录 KEY 30、MOTION、BUTTON 272 及实屏动态。放大窗口后旧探针收到 SIGABRT，旧脚本只检查动态与关机而误报通过。镜像内 window 与缓存工具链按源码复编的二进制散列一致。其 Wayland 回调更新宽高，绘制循环仍用原交换链，放大时目标范围越界。按补充授权只替换独立只读测试工具盘中的临时探针，在尺寸变化时重建交换链，未重建或修改 M8 镜像。补测 554×544 至 666×844，宿主实屏上下半区红色像素从 24162/72574 翻转到 72548/24132，放大后从 135214/45054 翻转到 45050/135208，重建后持续至帧号 85，未再异常。两次均正常关机。已有 WHPX 00002095 警告仍在。最终包 88 个文件与实测包逐项内容相同，DLL 与 .3 相同，usb-host 可用，PE 普通与延迟导入无 SDL。未替换 CS64 全局安装。

## V2.9 · Windows Server 2025 与 QEMU 11.2.0.3

[Windows x86_64 发布包及源码](https://github.com/dsoyet/winq-emu-qemu/releases/tag/v11.2.0-win32-vulkan.3) 使用 [QEMU 806560635](https://github.com/dsoyet/winq-emu-qemu/commit/806560635022f7fb46952065d3649151079dccad) 和 [virglrenderer 9a317a2](https://github.com/dsoyet/winq-emu-virglrenderer/commit/9a317a2718181d46a54cbb5544f87d5b1a2ec184)。ZIP SHA-256 为 `dd0ee0dfd8ed6c7b145ce0d6b547a334ab7f74856d7212bcaca2597c00f1b2b9`。已装 dev/qemu 的主机在客体正常关机后执行以下命令，最后一行在虚拟机目录执行。

```powershell
scoop update
scoop update qemu -g
qemu-system-x86_64.exe -readconfig 2025.cfg -nodefaults -cpu host
```

升级前检查 `[netdev]` 下的所有 `hostfwd`。旧版字典只保留最后一条，新版按命令行的多值语义处理。CS64 的原配置不变，SSH 2200 和 RDP 13389 均只监听 127.0.0.1。

**根因与边界**　CS64 的 RTX 4080 Laptop 上，普通缓冲区的类型掩码为 `0x1f`，OPAQUE_WIN32 为 `0x0f`。V1 已修正外部缓冲区和线性扫描输出查询，其他分配仍可选中 CPU 可见的本地显存类型 4。旧版强制为可映射分配请求 NT 导出。在 11.2.0.2 的 WindowsTerminal 上捕获到 ctx 105、4096 字节、type 4、export 0x2、vkAllocateMemory 返回 -2。资源 508 的 Blob 77 找不到内存，随后释放触发 Venus 解码错误，资源 509 再次失败。失败发生在导出句柄和扫描输出之前。相同大小的独立分配也曾成功，故障间歇出现。

故障时的客体事件显示 LogonUI 在 `venera_vulkan_virtio.dll` 中反复以 `0x40000015` 退出。旧版复现时设置和终端出现同模块异常。登录进程当时没有逐条分配日志。原生窗口空格按下和释放通过 Input Core 和 PS/2 到达客体，登录策略未要求 Ctrl+Alt+Delete。未改键盘、认证、窗口后端或驱动。修复针对有一致性系统内存可选的 NVIDIA 独显，保留内存索引和本地显存用途，在普通和带扩展链的内存属性查询中统一去掉该 BAR 类型的 CPU 可见性。诊断用 `-d guest_errors` 和进程环境 `VIRGL_LOG_LEVEL=info`，不要在输入凭据时跟踪按键。

**2026-12-30 验收**　按 [SPEC 第 24 节](SPEC.md) 直接使用已备份的原盘和原配置，单实例正常关机切换。Server 2025 26100.34034，Venera 0.2.5.193 已启动。候选版从引导到正常关机共 203 次 Blob 创建，无 `0x10c / 0x1200`。用户在原生窗口完成登录，Win32 点击后客体报告 (620, 360)，宿主实屏由 RGB (72, 61, 139) 变为 (0, 128, 128)，Esc 关闭窗口。D3D11、D3D12 均为 Venera 1af4:1050，Vulkan 为 Venus NVIDIA，三项退出码 0，中心 ff0000ff、背景 ffff0000。SSH、RDP 协商和 TCP QMP 正常。

M8 经 WHPX 启动，Niri 列出 EGL 和 Vulkan 窗口，VirGL 和 Venus 均使用 NVIDIA，Vulkan 读回通过。首次宿主定位窗口失败，经补充授权单独补测动态实屏。红色像素上下半屏计数由 47124 / 141990 变为 141375 / 47124，两次均正常关机。隔离 Scoop 全局目录安装、WHPX 启动、usb-host 帮助和 PE 导入检查通过，无 SDL，唯一变更 DLL 为 libvirglrenderer-1.dll，SHA-256 为 `b6d22f1c2d466570dafccd3f1b45b1675192f94c69d4a2939d3c73e26f533fa6`。未更新 CS64 全局安装。

## Windows 11 Enterprise LTSC 2024

L0 和 L1 共用一次离线构建，在 `dist/ltsc` 中运行独立实验客体。见 [配置](config/ltsc.json) 和 [资源与兼容性报告](LTSC.md)。无需在 VM 中运行 Windows 安装程序。原 M1、V0 至 V2.7 入口和磁盘保持独立。

1. 在 CS64 的普通 PowerShell 7 中运行 `task l0:scan`。检查 `dist/ltsc/media.json` 的 DISM 索引、Edition、版本、语言、架构和 ISO 散列。构建严格按配置选择，不会随目录新增文件漂移。
2. 运行 `task l1:build`（同 `task l0:build`）。需要现有 [V2 驱动包](V2.md)、[V2.7 发行包](V27.md)、Scoop QEMU 11.2.0、Rust MSVC、dumpbin、V2 的 UCRT64 工具和仅含一把公钥的 SSH agent。软件优先复用本机缓存，缺包按固定版本和散列获取。仅离线磁盘操作自动提权。
3. `task l1:run` 启动单窗口并等候本地登录。首次启动从系统盘完成 specialize 和 OOBE，期间只允许显式网络转发，随后自动关机并以正常网络重新启动。用 Ctrl+Alt+Space 打开启动器，Ctrl+Alt+Enter 启动 Nushell，Super+Z 和 Super+B 打开 Zed 和 Chromium。`task l1:ssh` 以 coreadmin 登录维护控制台，`task l1:stop` 通过 SSH 正常关机。SSH 2216 和 QMP 44216 仅绑定宿主回环。首次 SSH 连接登记主机公钥，此后严格校验。桌面配置错误见客体 `C:\Core\session-error.txt` 和 `session.log`。
4. 在干净的实验客体依次运行 `task l1:sample`、`task l0:test`、`task l1:test-zed`，关闭 Zed 后运行 `task l1:test-browser`。GPU 探针使用相邻 Buildroot 的固定 draw.c 和 dist/m23 头文件。浏览器测试使用 Bun 和临时回环 SSH 隧道。当前 WebGPU 无硬件适配器，该项会使整套浏览器测试返回失败；用 `task l1:dxgi` 复现签名限制。测试会操作交互桌面、写入测试项目及下载文件，结果保存在 `dist/ltsc`。

`base.qcow2` 为只读系统盘，`run.qcow2` 为持续使用的差分盘，`data.qcow2` 为独立 32 GiB 数据盘，客体 D 盘保存项目和开发配置。重建前先关机并保留整套旧盘和主机密钥记录，使用干净输出目录。差分盘记录基盘绝对路径，保留旧盘时须维持父链。基盘含随机普通用户自动登录口令，实验客体启用 Venera 测试签名，整套文件仅限本地使用。维护账户口令在客体生成，SSH 只接受构建时的公钥。

## 既有 Profile

V2.6 和 V2.7 的 [镜像、原生显示构建及验收](V27.md) 位于 `v26-v27` 分支。使用 `task v27:lab -- -Image <镜像编号>` 在独立系统盘和数据子盘启动原生无 SDL 版本，随后用 `task v27:stop` 关机。原有入口保持不变。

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

在 CS64 上，五 CAB 的 `no-monitor` 配置通过原生 Vulkan 宿主窗口的 D3D11、D3D12、Vulkan 和 Rust 双窗口验收。使用 [独立构建和复现命令](#v1-图形虚拟化与独立复现)。[实机记录](#cs64-实机记录) 区分宿主像素、离屏读回和短时稳定性。下方默认 v1 及原 WINQ 的黑屏记录保留作历史对照。

Server Core 仍是默认底座。V1 沿用 Validation OS 2026.11 (26100.10068)、Nu 0.118.0 和 V0 的 GenImage、DISM、VHDX、BCDBoot、QCOW2 流程。WHPX 使用 host CPU、8 vCPU、8 GiB。基础盘只读，运行数据留在 dist/v1。图形实验涉及测试签名和可见的 SDL 窗口，仅用于隔离的驱动开发环境。

### 复现

1. 执行 `task v1:build` 后用 `task v1:test` 验证 SSH、Nu、UTF-8、HTTPS、持久化、VirtIO、防火墙、五次原地重启、两次冷启动与关机。交互操作依次用 `task v1:boot`、`task v1:ssh`、`task v1:audit`、`task v1:stop`。通过回归后用 `task v1:compare` 输出 comparison.json。
2. `task v1:vga-control` 在 V0 子盘运行 Win32 对照。`task v1:test-window` 在 V1 新盘检查 WinSta0、Default 桌面、Win32 窗口、键鼠、退出、DXGI 枚举和 VGA 像素。
3. 初次用 `task v1:driver` 从已关机的 M2.0 Venera 实验盘以 snapshot 导出签名包。保留相邻 Buildroot 的 dist/m23 探针、着色器头文件和 external/probe/draw.c。依次运行 `task v1:test-gpu` 和 `task v1:test-present`，二者共用回环端口 2205，须串行。后者从前者的关机盘派生新盘。保持宿主桌面解锁，测试会将自己的 SDL 窗口置顶。采样点遮挡时丢弃该样本。GL 模式 QMP screendump 可能报 no surface，须结合 scanout.trace 与真实 SDL 像素判读。
4. 用 `task v1:build -- -Preset dx` 等选择 config/validation-os 下的 CAB 清单。diagnostic、lsm、gui、no-monitor 各写 dist/v1 下的同名指针。其他配置更新 current。各 test 入口可附加 `-- -BuildId <32位构建ID>`。基础记录位于 dist/v1/build-*/ 下的 build.json、api.json 和运行目录内 test.json、audit.json。图形证据位于 dist/v1/{window,gpu,present,power}/build-*/运行ID。保留 backing 链。不要发布带有密钥或证书的本地产物。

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

### 原始 WINQ 11.2.0 的分层结果

1. **驱动与设备**。默认 v1 的 gpu/build-a5*/176f*/ 记录 VioGpu3D RUNNING、PCI 1af4:1050 started=1 problem=0、ICD 注册及非软件 DXGI 适配器。专用盘有 SSH、重启和冷启动记录。SSH 会话 0 的 Vulkan -3 和 D3D 0x887A0004 与 M2.0 症状相同，改由 start.cmd 在交互会话运行同一探针后成功。Server Core 的根因仍待独立复验。
2. **硬件离屏通过**。D3D11、D3D12 各一次，Vulkan 分别选择 NVIDIA 10de:27e0 和 Intel 8086:a788 各六次，三角形中心 ff0000ff，背景 ffff0000。上述目录的 engines.csv 和 engines-resampled.csv 对应 QEMU PID 29972，两个 3D 引擎峰值分别为 7.154% 和 0.946%。diagnostic 的 PID 40888 同次采集为 8.471% 和 0.609%。这些是测试期间活动，不能当作空闲占用。
3. **窗口提交部分通过**。无 DWM 的默认盘创建 DXGI 交换链返回 80004001，Vulkan 交换链返回 -3，Mesa 报无 DirectComposition。没有启用 GDI 回退。加入 Graphics 后普通与无边框窗口可以提交，dx 的 present/build-493*/104*/ 有交替读回和成功 Present，但 displayed 和帧统计为零，只有初始 scanout。theme、4 GiB hostmem、旧 WINQ 11.0 对照也未恢复动态画面。没有证据证明仅升级 11.2 导致故障。无 DWM 可以硬件离屏，窗口是否必须依赖 DWM 仍未确定。
4. **实际显示失败**。diagnostic 的 present/build-a37*/654*/ 中，D3D11/12 各两种模式每轮 60 帧，每轮 12 个红蓝读回样本正确，DXGI 统计 count 达 54，displayed 仍为 0。Vulkan Win32 WSI 普通窗口含 resize 重建共 50 次提交，全屏 25 次。各模式记录了键鼠与关闭。scanout.trace 有 371 次 SET_SCANOUT_BLOB 和 379 次 FLUSH。samples.txt 的 69 个无遮挡宿主样本中 66 个为 000000，3 个为 1d0c03，未出现预期动态红蓝图案。未证实 Independent Flip。
5. **宿主路径缺口**。6da210f0 的 hw/display/meson.build 只在 Linux 选择 virtio-gpu-udmabuf.c。Windows 的 virgl_cmd_set_scanout_blob 检查 fd 后调用 virtio_gpu_update_dmabuf，交付 EXE 中 0x1402ad2f4 调用 0x1402aa4f0，后者只有 xor eax,eax 和 ret。后续 virtio_gpu_update_scanout 只更新元数据。常规 SET_SCANOUT 的 GL 纹理绑定路径与此不同。命令 trace 位于参数检查之前，无法证明宿主导入了共享图像。需解决 Windows GPU 资源导入与同步，未做 CPU 拷贝替代。
6. **关机稳定性未通过**。未观察到 WHPX VP exit 4 或解码异常。部分呈现盘关机时 QEMU 发生 C0000005，present/build-493*/104*/fault.log 记录执行地址 0，栈顶返回地址 libvirglrenderer-1.dll+84600，对应 vrend_destroy_context 中经 epoxy_glBindTransformFeedback 的间接调用。尚未确认对象和上下文生命周期根因。保留原始二进制和故障盘。

默认 v1 继续用于最小硬件离屏验证。下文的实验后端和 GUI 镜像单独构建。

### V1 图形虚拟化与独立复现

`e2edd8a` 是离屏阶段的检查点。上述黑屏和崩溃描述针对原版。新分支保留原始工具和只读基础盘，默认仍用原版。对照 [gfxstream 和 Rutabaga 实测](GFXSTREAM.md)。`task v1:test-gfxstream` 只验证 Windows Host 和 capset 3，Venera 使用 Venus capset 4，协议不直接兼容。

`task v1:interop` 在宿主可见桌面独立运行，复用 M2.0 UCRT64 和两个经哈希核对的 Buildroot 着色器。252×252 RGBA8，NVIDIA 和 Intel 在各自物理设备上跨进程、跨 VkDevice 导入 OPAQUE_WIN32 内存、semaphore 和 fence。两卡的 linear、optimal 均通过读回及 HWND 四帧翻转三角形双点采样。linear offset 为 0，pitch 为 1024，Intel 需要专用分配。WGL 选择 NVIDIA，只列出 GL_OPTIMAL_TILING_EXT。直接 optimal 纹理和非专用 linear PBO 读回通过。直接 linear 纹理和 Intel GL 未测。句柄要求设备和驱动 UUID 都匹配，未尝试不兼容的跨卡导入。保留 dist/interop-*/results.json 和原始日志。研究参考 [gl_vk_simple_interop](https://github.com/nvpro-samples/gl_vk_simple_interop/tree/f6ba11ff13c38410901c1a7128c42f784c0d067b) 与 [gl_vk_async_copy](https://github.com/nvpro-samples/gl_vk_async_copy/tree/7bfe239553c3e266c682628477bf4a47dda9ccbe)，均为 Apache-2.0，未并入代码。

保留 M2.0 构建目录、UCRT64、Vulkan 头和相邻 Buildroot 的原有验收镜像。另需 MSVC、Windows SDK 26100 和 Rust MSVC 工具链。下文优先使用五 CAB 的 no-monitor。名称表示省略 Connectivity-Devices 包，仍有实际窗口。各图形任务在可见桌面上串行运行。首次使用前按上文准备驱动。每个任务创建独立子盘，保留失败盘、应用日志、scanout.trace、samples.txt 和 JSON。仅在专用驱动盘内启用测试签名。没有修改宿主安全配置、正式镜像、Buildroot 源码或默认工具。

```powershell
task v1:display
task v1:build -- -Preset no-monitor
$id = Get-Content dist/v1/no-monitor
task v1:test -- -Backend base -BuildId $id
task v1:test-gpu -- -Backend display -BuildId $id -Native
task v1:test-power -- -Backend display -BuildId $id -Native
task v1:test-present -- -Backend display -BuildId $id -Native
task v1:test-gui -- -BuildId $id
task v1:test-linux
```

`dist/m20/display.zip` 包含 WINQ-EMU 11.2.0 [f44472bae](https://github.com/dsoyet/winq-emu-qemu/commit/f44472bae896c92452167aed3f2cc3462c8af78d)、virglrenderer 1.3.0 [ff016af](https://github.com/dsoyet/winq-emu-virglrenderer/commit/ff016af3ac3392011b2b31079ca09b9a508fe25b)、运行库、固件、许可和两份清单。本次 ZIP 的 SHA-256 为 `5C9F3F900E60F9B43C08A36B8DC01741417B5CB1FB0A6A4D195DD7D489A30ECC`。逐项核对 22 个运行文件和 43 个固件。固件目录用 `-L <解压目录>\share` 指定。用于本机独立验证，重建会改变时间戳和包哈希。Buildroot 使用默认路径，勿设置 WINQ_BLOB_GL 或 WINQ_BLOB_VK。

#### 诊断和显示路径

- 无 DWM 的 v1 支持离屏绘制。monitor 加 TerminalServices 得到五 CAB 的 lsm，DWM 进入连续 scanout，TermService 停止，未再复现 DispBroker.dll+0x5B1DD。不能归因到单个 DLL 或服务。此包引入 LSM 和 RDP 相关文件，未启用远程桌面。Rust 首轮因缺少 UXTheme 的 SetWindowTheme 未能启动，gui 仅再加 Graphics-UXTheme。声明和生成日志均为六个中性 CAB，离线 DISM 共 26 个包。完整 graphics.pkg 仍仅作诊断。
- 除了 Windows 的空 DMA-BUF 更新函数，还发现了分配属性错误。外部缓冲区查询须与实际创建使用相同的外部句柄类型。NVIDIA 的可用位掩码从 0x1f 收窄为 0x0f。WSI 的一笔 859392 字节 linear image 在 type 4 上返回 -2，后续创建 blob 引用了不存在的内存，产生 0x10c 错误。修复限定在受支持的 Win32 外部资源，导入时采用导出分配的实际类型并校验所需属性。
- `-Backend display -Native` 启用 WINQ_BLOB_VK。QEMU 通过 renderer 获取复制的 NT HANDLE，核对设备与驱动 UUID、格式、分配大小、内存类型、偏移和行距。仅支持主输出的非专用线性 32 位资源。同 GPU 的 VkBuffer 别名经复制、blit 到 HWND 交换链。外部队列族获取和释放、图像布局转换、重取 fence、[逐图像呈现信号量](https://docs.vulkan.org/guide/latest/swapchain_semaphore_reuse.html) 和 FLUSH 回复前的队列等待分别处理。宿主显示代码不通过 CPU 搬运逐帧像素，存在 GPU 内复制和同步等待。Venera 的旧式 Blt 分支仍可能使用 CPU，未测整个客体的复制字节数。依赖 Venera 在 FLUSH 前完成生产，跨设备生产者与消费者之间尚无独立的外部信号量协议。
- HWND 消息线程通过有界队列向 QEMU 主循环转发键鼠。缩放重建交换链，关闭后下一次有效刷新重新建窗。保留启动阶段 SDL 和现有 VirGL，Vulkan 呈现本身不调用 GL。未引入 GTK 或新 GUI 框架。QEMU 运行库仍含 GLib。桌面探针过滤 PID、窗口类和遮挡，逐模式要求同一采样位置先后出现红蓝两色。Rust 双窗口还要求左右两点的相反颜色交替。输入由测试程序向该 HWND 发送 Win32 消息，客体记录事件。
- 不带 `-Native` 的 display 是 GL 诊断路径。它用 PBO 按行距解包到纹理，等待 GL 完成。早期 rect4 诊断中客体渲染结果有红蓝，SDL 合成前 362 次纹理读回全为零，不能以收到 FLUSH 认定通过。没有证明 GL 黑屏的唯一根因。可设置进程环境 `WINQ_SAMPLE=1` 额外读取单点、`CORE_UMD_LOG=1` 采集 Venera 与 DXVK 日志、`CORE_EXCLUSIVE=1` 检查 DXGI 独占请求、`CORE_SYNC=1` 在新子盘设置 VENERA_PRESENT_GPU_WAIT=0。验收不使用这些覆盖项。
- 原关机样本保留于 present/build-a37*/aef7*/renderer.dmp 等目录。此次将 Windows scanout 清理移回主循环，销毁上下文前排空代理请求、等待工作线程退出，并配对释放同步句柄、MMCSS 注册和线程计时器。renderer 的 tests/win32-fences.c 连续创建销毁 100 个上下文，每个提交 64 个 fence 后立即销毁，旧版回调 0，交付版 6400，错序或非法回调 0。
- `dist/interop-intel-life` 留存独立 Intel 最小复现、构建脚本和原始 JSONL。固定导入设备时，8 次 1 MiB 映射释放后 WDDM 仍记录 12165120 字节。销毁导入设备后，8 次轮换均恢复到非导入设备的基线 1896448 字节。移除最后一个映射后按需销毁 Intel 导入设备，其他适配器沿用常驻模式。NVIDIA 重启中 PDH 曾显示约 24.8 MB/轮的增长，未得到 WDDM 进程提交量的印证。参见 [Microsoft 对计数器的说明](https://learn.microsoft.com/en-us/troubleshoot/windows-client/performance/gpu-process-memory-counters-report-wrong-value)。下文使用 D3DKMT 进程数据，适配器总驻留量另列于原始记录，Intel UMA 的 local 含系统内存。

#### CS64 实机记录

##### 五 CAB 候选 no-monitor

在六 CAB 的 gui 上只去掉 Connectivity-Devices，从相同原始 ISO 重新组装为 `35336652e69948f6b59ad5b950793c6d`。选择 Apps、PnP、Graphics、Graphics-UXTheme 和 TerminalServices，保留 DWM。定制 WIM 减少 12.63 MiB，驱动减少 38 个。它是本次通过实际窗口测试的最小组合，尚未穷举所有可选配置。

- 四 CAB 的 theme 只比它少 TerminalServices。复用已装相同版本驱动的差分盘，使用同一交付包重测。运行 `44bcce3e` 的 D3D11/12 交替读回及 Vulkan 75 次提交成功，但全程仅 2 次初始 FLUSH、0 次 SET_SCANOUT_BLOB、90 次采样均没有可见的目标 HWND。保留失败报告。该对照不能单独确定 DispBroker 的具体缺失依赖。
- 五 CAB 的 `gpu/…/fb08c0fb` 从新差分盘安装 Venera。D3D11、D3D12 各一次和 Vulkan 每张卡六次三角形读回均通过。宿主 PID 25208 的 NVIDIA 和 Intel 3D 引擎活动峰值分别为 18.433% 和 1.105%。
- `present/…/3c2cb282` 记录 375 次 SET_SCANOUT_BLOB、379 次 FLUSH，三个共享缓冲区均为 type 1、4096000 字节、stride 5120、offset 0。未记录图形命令错误。D3D11/12 和 Vulkan 都通过了普通窗口缩放、无边框显示、关闭、键盘和相对鼠标检查。宿主窗口缩放并重新打开，58 个有效桌面样本覆盖全部六轮，同点均有红蓝变化。

|API 和模式|提交帧|桌面采样|首次返回 ms|提交 Hz|Present p50 / p95 μs|
|---|---:|---:|---:|---:|---:|
|D3D11 普通|60|7|413|11.43|1763 / 2620|
|D3D11 无边框|60|9|436|11.34|3214 / 4493|
|D3D12 普通|60|12|729|10.85|200 / 323|
|D3D12 无边框|60|10|682|11.07|206 / 306|
|Vulkan 普通|50|14|662|7.47|58 / 115|
|Vulkan 无边框|25|6|650|8.16|67 / 112|

`present/…/91190f13` 的 winit + wgpu 测试每次提交两个窗口，均验收 resize、销毁重建、实际颜色交替和输入。首对返回、间隔及显存口径与下方六 CAB 组相同。

|后端|帧 / 桌面采样|键 / 移动|首对返回 ms|持续秒 / 每窗 Hz|帧间隔 p50 / p95 ms|本地 / 非本地 MiB|
|---|---:|---:|---:|---:|---:|---:|
|Vulkan|600 / 47|47 / 8|1012|30.64 / 9.76|100.33 / 101.16|213.91 / 522.14|
|DX12|600 / 55|53 / 4|1050|29.99 / 9.97|100.28 / 100.95|538.42 / 519.05|

`power/…/7a44cca4` 通过 5 次同进程重启（PID 792，平均 10.68 秒）、2 次新进程冷启（PID 35988、34948，平均 7.95 秒）及 3 次正常关机。首次启动验证 SSH、Nu 0.118.0、真实 PTY 和 HTTPS。每轮记录 Winlogon、DWM、VirtIO 网络和块设备、VioGpu3D、PnP 以及 TermService 停止。七轮重启后每轮验证双卡绘制、读回和显式释放。

- 热重启期间宿主进程句柄 1360–1396。NVIDIA 本地组提交量 172724224–172736512 字节，非本地组热启为 420777984、冷启为 416583680 字节。Intel 每轮均回到 0 项、0 字节。Rust 稳定阶段 Vulkan 连续 4 个本地分配样本均为 777 项，DX12 连续 5 个样本均为 795 项，均未见持续增长。
- 最后一轮冷启空闲 CPU 0.27%，可用内存 7641 MiB，分区 9884.48 MiB，含 pagefile 8192 MiB、swapfile 256 MiB。26 个服务、37 个进程、2611 个 DLL。QEMU 的 3D 引擎按 PID 各取十个一秒样本，NVIDIA 平均 0.299%，Intel 0%。各次 QEMU 退出码为零，未观察到访问冲突、WHPX VP exit 4、解码异常或死锁。每份 stderr 都有 Ignoring request for interrupt vector 0 警告。

##### 六 CAB 对照组 gui

六 CAB 构建 `c551c75c` 源自哈希核对过的原始 ISO。重建证据使用 dist/v1 下的运行 ID 前缀。服务器及历史盘未改写。

- `gpu/…/4b42b50e` 装入 Venera 0.2.5.193，WDDM 设备 1af4:1050 started=1、problem=0。会话 1 中 D3D11/12 分别读回三角形，Vulkan 指定 10de:27e0 和 8086:a788 各六次，中心 ff0000ff、背景 ffff0000。相同 PID 3488 的双卡 3D 引擎有活动，22 个采集周期内的峰值分别为 21.459% 和 0.736%。D3D 选择 Venera，实际窗口由 NVIDIA 扫出。没有将 Intel 离屏结果计为 Intel 客体窗口验收。
- `power/…/728a668b` 在 WHPX、host CPU、8 vCPU、8 GiB、virtio-vga-gl、1 GiB hostmem、VirtIO 块设备和网络下通过。5 个客体发起的 QMP RESET 对应同一 PID 9876 和创建时间，随后冷启 PID 2460 和 13748。三次正常关机。每轮核对 Winlogon、VioGpu3D、DWM、TermService 停止、文件、注册表、配置和主机密钥。首次另验 PTY、Nu 0.118.0、UTF-8 和 HTTPS。早期独立运行 power1 的 DNS 失败仍留存。没有调整网络来跳过检查。
- 热重启平均 10.73 秒，冷启平均 10.26 秒，计至客体新会话可通过 SSH 查询。七次重启后的双 GPU 探针均显式释放 Vulkan 对象。Intel 本地组每次为 0 字节、0 项。NVIDIA 本地组在 172728320–172744704 字节之间，非本地组均为 416583680 字节。热重启后进程句柄 1399–1435。最后一次启动的客体空闲 CPU 为 0.47%，可用内存 7638 MiB，系统分区 9921 MiB，含 8448 MiB 分页，26 个服务、37 个进程、2728 个 DLL。QEMU 3D 引擎按 PID 每秒一次取十个样本，NVIDIA 平均 0.285%，Intel 0%。该结果只覆盖验收时段。

`present/…/0fe2e7f9` 使用同一显示包和生产者默认等待设置。三个主缓冲区 ID 为 30、32、34，分别为 4096000 字节、type 1、stride 5120、offset 0。trace 记录 377 条 SET_SCANOUT_BLOB 和 381 条 FLUSH。宿主交换链从 944×601 缩为 533×327，再以新 HWND 重开。六轮均通过硬件绘制、读回、同点实际像素、键盘、前台 Raw Input 和关闭检查，普通窗口还重建了客体交换链。

|API 和模式|提交帧|有效桌面采样|首次返回 ms|提交 Hz|Present p50 / p95 μs|
|---|---:|---:|---:|---:|---:|
|D3D11 普通|60|7|444|11.30|1777 / 2776|
|D3D11 无边框|60|9|492|11.30|3083 / 4812|
|D3D12 普通|60|11|890|10.84|210 / 326|
|D3D12 无边框|60|11|604|11.06|202 / 340|
|Vulkan 普通|50|13|663|7.50|58 / 113|
|Vulkan 无边框|25|7|650|8.15|65 / 164|

首次返回从进入客体程序 main 起算。每帧主动休眠 80 或 120 ms，统计含读回、窗口变化及宿主采样干扰。Present 时长是客体 CPU 调用时间。桌面采样低于提交频率，不提供逐帧到屏延迟、峰值吞吐或 Independent Flip 结论。旧的 c34bd8b8、2733e98f、eb3bd4d9 样本中，普通窗口可能因指针移出客户区收不到 WM_MOUSEMOVE，窗口捕获与设定起点均未稳定解决。现在读取前台输入设备的非零位移，每轮至少两次。日志中可见反向的 (22,6) 和 (-22,-6)，仍须区分相对输入与绝对指针对齐。

`present/…/f9fdd725` 使用 windows-rs、winit 和 wgpu 26，宿主静态链接 CRT，客体仅下发 EXE 和启动命令。每个后端同时显示两个相反颜色的 Win32 窗口，左窗缩放，右窗关闭并等 Destroyed 后重建，结束前等待 GPU 并销毁所有窗口。每轮向两个 Surface 各提交一次，目标间隔 100 ms。设备选择排除 CPU 类型，Vulkan 报 Venus NVIDIA，DX12 报 Venera 1af4:1050。下表为提交测量和稳定期的 QEMU 进程 WDDM 数据，包含 DWM、VirGL 和显示后端。

|后端|帧 / 桌面采样|键 / 移动|首对返回 ms|持续秒 / 每窗 Hz|帧间隔 p50 / p95 ms|本地 / 非本地 MiB|
|---|---:|---:|---:|---:|---:|---:|
|Vulkan|600 / 48|47 / 7|1069|30.66 / 9.75|100.30 / 101.69|213.90 / 522.14|
|DX12|600 / 56|53 / 7|983|30.00 / 9.97|100.34 / 100.88|538.41 / 519.05|

每个后端去除首个建窗期样本后，Vulkan 连续 4 次为 775 项本地分配，DX12 连续 5 次为 792 项。两个后端各自的提交字节数也保持不变。没有测量数小时持续负载、不同驱动或真实键鼠设备的端到端延迟。

#### Buildroot 兼容性

`dist/m20/linux-display-r9bebxrp` 的 qemu.sha256、result.json 与三组 gpu.json 对应上述交付包。测试复制既有镜像和验收脚本，使用快照、WHPX 和 host CPU，未切换 Buildroot 默认工具。

|镜像组|本轮结果|
|---|---|
|M2|VirGL OpenGL、Venus Vulkan、双 GPU 读回及引擎、scanout、重启通过。|
|M2.2|Niri、默认 DMA-BUF、并发 EGL/Vulkan、动态显示、键鼠滚动、移动、关闭重开和重启通过。trace 有 52 次 unref、40 次 unmap、9 次 context destroy。488 个 fence 请求和响应逐 ID 配对，在途数归零。|
|M3|默认 DMA-BUF 和 Zed 通过，两次启动报告 NVIDIA Venus、is_software_emulated=false，日志出现 ZED-PASS。|

Zed 自检报告前台任务停顿 522 和 436 ms，另有后台任务告警。已有 Buildroot M3 的 boot.log 同处有 429 和 381 ms 的前台告警。均自行恢复，没有证据将差异归因于单个补丁。未观察到 renderer 崩溃或永久阻塞。

#### 统一配置的资源对照

在具有本机归档基线的工作区，原 V1 与五 CAB 盘分别在 dist/v1/controls 下创建独立差分盘。首个命令指定本机原 V1 构建 ID。若已按上文运行候选盘的 base 测试，可直接使用其结果。对照脚本要求四组 QEMU SHA-256 一致，归档输出为 `dist/v1/comparison-35336652e69948f6b59ad5b950793c6d-common.json`。

```powershell
task v1:test -- -Backend base -BuildId a5b7c838e69749cc882b6fcd102ef87e
$id = Get-Content dist/v1/no-monitor
task v1:test -- -Backend base -BuildId $id
task v1:compare-gpu -- -CommonQemu -Candidate $id
```

CS64、官方 QEMU 11.2.0（CD9D629D）、Q35、WHPX、host CPU、8 vCPU、8 GiB、标准 VGA、无宿主显示。各组 1 次首启、5 次原地重启、2 次冷启。最后一轮等待 30 秒，CPU 采样 5 秒。容量单位 MiB，时间单位秒。M1 与 V0 为同机历史样本，两个 V1 为本轮依次实测。构建负载和采样日期不同，不宜单凭时差推断组件开销。

|组与运行 ID|源 / 定制 WIM|基础 / 差分 QCOW2 分配|分区总量 / 扣除分页|可用内存|CPU %|
|---|---:|---:|---:|---:|---:|
|M1 c486c6c8|7440.20 / —|7842.12 / 658.94|10046.06 / 8126.06|7175.09|1.05|
|V0 f56f77fd|240.94 / 261.52|858.88 / 53.38|9395.19 / 947.19|7752.29|0.04|
|原 V1 0cd7f710|240.94 / 268.47|876.94 / 52.75|9413.87 / 965.87|7755.86|0.04|
|五 CAB b160e38e|240.94 / 344.94|1080.25 / 59.00|9643.64 / 1195.64|7700.66|0.23|

|组|CAB / 包 / 驱动|服务 / 进程 / DLL|构建|首次 SSH|冷启均值|重启均值|
|---|---:|---:|---:|---:|---:|---:|
|M1|— / 61 / 367|40 / 60 / 15813|133.67|107.79|9.47|12.07|
|V0|1 / 6 / 152|21 / 34 / 2177|105.64|9.65|4.26|10.71|
|原 V1|2 / 10 / 152|21 / 34 / 2217|96.39|14.92|9.40|10.95|
|五 CAB|5 / 22 / 165|25 / 34 / 2603|221.93|14.79|9.39|11.15|

Validation OS 按在线根目录清单扣除 pagefile 8192 和 swapfile 256。M1 用只读方式核对固定对照盘关机后的 NTFS 文件长度，pagefile 1920，未见 swapfile，扣除值为估计。M1 包和驱动来自在线 DISM 清单，Validation OS 来自离线清单，CAB 计显式选择项。五 CAB 的 API 清单为 22330 项。标准 VGA 对照不运行 GPU 应用，因此没有可比的四组显存、GPU 帧率或帧延迟。实际 GPU 数据见上方独立测试。

## V2 开发桌面（CS64 实验）

**部分通过。** 本地开发、原生 Zed、Codex ACP 认证界面和 Chromium WebGL2 可用。浏览器的 HTTPS、下载和 WebGPU 仍失败。桌面使用 Administrator 的受限令牌，保留相同 SID。独立普通账户登录尚未实现。限制和证据见 [V2 验收](V2.md)。

本机专用，仍须遵守 Validation OS 使用限制。保留 V0、V1、M1 入口和历史镜像。所有命令在仓库根目录的 PowerShell 7 执行。需要前文 V1 的 Scoop/MSVC、MSYS2 UCRT64、Rust、QEMU、SSH Agent 单个公钥、Bun、uv 和 Task。使用可见且未锁定的交互桌面，串行运行图形任务。

1. 准备 config/validation-os/profile.json 指定的原始 ISO、E:\HD\ISO\virtio-win.iso、dist/m20/display.zip、dist/m20/ucrt64、相邻 Buildroot 的 M2.3 探针与 Vulkan 头文件。保留 dist/v1/driver 下与 config/v2/driver.json 匹配的完整签名包。首次输入来源见上文 v1:driver。已缓存签名包时无需启动任何历史实验盘。签名目录含安装时生成的 CAT，重新签名的包不能替代原输入。
2. 运行 `task v2:build`。按 config/v2-dev.json、config/v2-dxvk.json 和 config/v2-chromium.json 固定下载、核验并解包，按 shell/Cargo.lock 构建，Rust 程序静态链接 CRT。在受保护的新 VHDX 上用 GenImage、DISM、BCDBoot 组装系统和应用。转换为只读 QCOW2 后，在新实验差分盘启用客体测试签名、重启、信任已固定的 CAT 签名者、pnputil 安装 Venera、再次重启、验证双卡硬件读回并正常关机。此层只读封存后更新 current。原始基础盘没有测试签名。构建会自动提升离线部署步骤。
3. `task v2:run` 使用最近构建的系统写层与持久盘，首次创建系统写层。SSH 就绪后使用 `task v2:ssh`、`task v2:audit`、`task v2:stop`。SSH 和 QMP 只绑定回环 2212 / 44214。管理 SSH 是 Administrator，勿向外网发布。CDP 仅在浏览器运行时开放客体回环 9222。
4. Alt+F2、Ctrl+Alt+Space 或点击背景打开 Win32 菜单。Z、N、B 启动 Zed、Nu、Chromium，R、S 确认重启或关机，X 退出到维护终端。菜单列出本地窗口。直启用 Super+Z、Ctrl+Alt+Enter、Super+B。修改 config/shell.json 后重建，可将 vulkan 改为 dx12。不回退到软件设备。
5. 关闭常用虚拟机后，`task v2:test` 用空白数据模板和独立差分盘复验五次热重启及两次冷启动。`task v2:test-present` 另起差分盘验证 D3D11、D3D12、Vulkan 窗口与全屏。
6. `task v2:lab` 打开另一套临时差分盘，端口 2213 / 44215。桌面就绪后分别运行 `task v2:test-dev`、`task v2:test-browser`、`task v2:test-zed`。后两项向客体发送按键并捕获宿主窗口。浏览器测试短暂建立回环 9223 SSH 转发，当前会返回非零，仍可单独运行 Zed 测试。它要求空白 Projects，只确认自己生成的测试目录的信任提示。日常使用时由用户决定是否信任项目，按 Ctrl+Alt+C 打开 Codex ACP 新对话。用 `task v2:lab-ssh` 排查、`task v2:compare` 汇总本机历史样本、`task v2:lab-stop` 关机。下一次 lab 会使用全新写层。测试输出在 dist/v2/test 下。

U: 由 dist/v2/data.guid 绑定至 data.qcow2 的 NTFS 分区。停机备份时一起保存 data.guid、data.qcow2 和 seed.qcow2。重建系统仅重用数据盘，测试和驱动安装使用 seed.qcow2 的独立子盘。项目、Zed、Chromium、Codex、Git、Nu 与 SSH 配置分别位于 U:\Projects、Zed、Chromium、Codex、Git、Config、SSH。默认配置只在缺失时写入。原生 SSH 客户端使用 `ssh -F U:\SSH\config`。测试远程构建只接受单次临时密钥和固定命令，仅编译和运行仓库探针。不要在实验环境导入真实凭据或依赖 DPAPI 密钥跨系统替换。

### M6 Windows 11 Minimal

M5 基线保留在 `dist/m5/d809cde79511462c8b6f1f4f31000ad7/`。该目录的 `source` 已包含 v128m 的 M5 修改，跳过 DismHost 缓解设置变更，固定封装时间与卷标，保留 ISOFOLDER。旧 M5 客体构建脚本仅供追溯，已撤下构建任务。

- 在 CS64 仓库根目录执行 `task m6:build`。复用上述源码、`config/m5.ini` 和已校验的 `dist/m5/UUPs`。使用新目录 `dist/m6`，不得覆盖现有构建。检查 convert.log 和 offline.log。封装失败时保留 ISOFOLDER，确认 WIM 已提交且完整后用修改版 convert-UUP.cmd 中对应的 cdimage 命令重新封装。
- 仅使用 `dist/m6/minimal.iso` 安装真机。独立的 lab.iso 含临时测试账户应答文件，仅限隔离虚拟机。不要将其与成品一起分发。
- `task m6:install` 创建独立空盘，使用 WHPX 和 UEFI 启动成品。通过本机回环 HMP 44266 发送空格确认光盘启动，WinPE 中按 Shift+F10，运行测试光盘上的 deploy.cmd。脚本仅用于空白 Q35 实验盘，在 WinPE 中用 DISM 应用索引 1 并通过 BCDBoot 部署引导。首次登录及重启后检查 serial.log 和桌面，等待正常关机。
