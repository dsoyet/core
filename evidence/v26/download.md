# WinVOS 下载路径

[固定 Chromium 源](https://chromium.googlesource.com/chromium/src/+/2d1cc99a86685ba61c84bf7922d234a7744cf625/components/download/internal/common/base_file_win.cc) 的 BaseFile::MoveFileAndAdjustPermissions 使用 IFileOperation，指定 FOF_NOCOPYSECURITYATTRIBS，从目标目录继承权限。V2 九包的 Windows.Storage 在 PerformOperations 和 PostMoveItem 返回 0x8007007f。原始复现与占位符接口证据见 [V2](../../V2.md#chromium)。

## 候选源码补丁

[固定版本补丁](../../patches/chromium/1783273.patch)仅在 WinVOS 上且已尝试 PerformOperations 并得到 ERROR_PROC_NOT_FOUND 时调用[独立实现](../../patches/chromium/winvos_download.inc)。仅处理 C: 和 U: 的普通 NTFS 文件。要求实际路径匹配，不接受重解析点、硬链接、多数据流或加密文件。源文件需读和删除权限，目标以 CREATE_NEW 独占创建并继承所在目录的 ACL。目标完成写入并刷新后才取消待删除状态，再标记源文件删除。冲突不覆盖，源文件已有 Zone.Identifier 等额外流时拒绝操作并保留源。此路径在同盘也需复制，无法替代完整 Shell 复制语义。

补丁保留 [DownloadItem](https://chromium.googlesource.com/chromium/src/+/2d1cc99a86685ba61c84bf7922d234a7744cf625/components/download/internal/common/download_item_impl.cc) 的中间路径、重名处理与最终重命名流程，以及 [DownloadFileImpl](https://chromium.googlesource.com/chromium/src/+/2d1cc99a86685ba61c84bf7922d234a7744cf625/components/download/internal/common/download_file_impl.cc) 在重命名成功后的 AnnotateWithSourceInformation。既有标记不会被无声丢弃。该版本 [BaseFile 的隔离结果映射](https://chromium.googlesource.com/chromium/src/+/2d1cc99a86685ba61c84bf7922d234a7744cf625/components/download/internal/common/base_file.cc) 允许 ANNOTATION_FAILED 继续，集成后仍须检查实际 Zone.Identifier。

## 旧版独立探针实测

- 在已启动的隔离 V2 lab 客体执行 `task v26:download-probe`。构建步骤固定原文件 SHA-256 并执行 git apply，将补丁后的两个文件输出到新的 dist/v26-download 下。单独运行 `pwsh -File scripts/v26-download.ps1` 只构建探针。探针编译同一个 .inc，使用独立句柄封装。
- [客体独立探针](download-probe.json)通过。SSH 管理员上下文分别验证 13 和 1048583 字节，从 C: 到 U: 的中文 .crdownload 文件和同目录最终名称。内容散列匹配，存在继承的 ACL，旧路径消失。冲突返回 0x80070050，显式拒写目录返回 0x80070005，已有 Zone.Identifier 的源文件返回 0x80070032 并保留原标记。首次测试发现 NTFS 在待删除时报告链接数 0，已将目标校验移至设置待删除状态之前。
- 未找到 Windows Chromium 完整源码和 depot_tools 构建环境。未编译、分发或运行打补丁的 Chrome，未验证新下载的来源标记。现用 V2.6 镜像仍含原版快照。不能将探针结果视为浏览器集成通过。

## 下载检查与回滚修订

以下修订只通过本地验证。对照固定版本缓存核验 SHA-256，应用补丁并用 MSVC C++20、`/W4 /WX` 编译独立探针，使用 Bun 打包浏览器测试。未编译 Chromium，未在客体重跑探针或下载套件。[探针](download-probe.json)和[浏览器](downloads-native.json)原始记录均来自修订前。

- 取消前要求同一 GUID 的全部已收进度仍为 inProgress，记录最新的正字节数。保留每次下载的所有 DownloadFileError，包括独立的 net_error。取消需收到 canceled、无残留文件，且错误记录只允许 USER_CANCELED。
- 使用九包系统已有的 findstr.exe 读取 Zone.Identifier。HTTPS 下载要求首行和唯一节名为 `[ZoneTransfer]`，且仅有一条 `ZoneId=3`。独立探针给源文件设置两行标记，验证拒绝移动后原标记仍在。旧探针仅检查单行 ZoneId。
- 目标首次设置待删除状态失败，或无法标记源文件删除且目标回滚失败时，候选补丁仅通过本次新建目标的独占句柄清理。支持 FileDispositionInfoEx 时尝试删除，仍无法删除则尝试截断。保留源文件并报告原错误。删除失败另记 MoveWinVosDownloadRollback，可能残留空文件，截断也失败时可能残留未标记内容。尚未实测这些异常分支。

## 交付层复验

执行 `task v27:lab -- -Image 5b768ee7cee8446181ae62c8a13b19f8` 加载[只读层](image.json)和独立空白数据子盘，依次运行 `task v26:test-network`、`task v26:test-downloads`，最后 `task v27:stop` 正常关机。QEMU PID 34812，两个套件结束时主窗口句柄相同，未见 SDL 模块。原生后端 [网络两轮通过](network-native.json)，[下载两轮失败](downloads-native.json)。各轮关闭浏览器后未见残留的 chrome.exe。

| 检查 | 原版 Chromium 实测 |
| --- | --- |
| 初次下载 13 字节文本 | 两轮 Runtime.evaluate 都超过 18 秒。早先原 V1 后端独立复现收到 13 字节后 MoveItem 失败 |
| HTTP 中文名、1048583 字节 | 出现下载 GUID 和进度，中途 MoveItem 报 FILE_FAILED |
| CDP 指定已存在的 repeat.txt | 两轮均在 MoveItem 返回 0x8007007f，未能验证冲突处理 |
| 日常浏览器默认路径重名 | 未测 |
| HTTPS 固定版本 REVISIONS | 两轮收到 660 字节，随后 MoveItem 报 0x8007007f，未得到最终文件和标记 |
| 主动取消 | 发送取消命令并收到 canceled，同时存在 FILE_FAILED。旧检查记录的 cancel=true 不足以证明主动取消生效。已收紧断言，未重跑 |
| 拒写 | 得到 FILE_FAILED，未出现期望的 FILE_ACCESS_DENIED |

原始记录的 `conflict` 使用 `Browser.setDownloadBehavior(allow)`，当时错误地期待自动生成 `repeat (1).txt`。[DevTools 固定版本实现](https://chromium.googlesource.com/chromium/src/+/2d1cc99a86685ba61c84bf7922d234a7744cf625/content/browser/devtools/protocol/devtools_download_manager_delegate.cc#94) 自行生成目标路径和 .crdownload 中间路径。只有 default 行为才将路径选择交给[浏览器下载管理器](https://chromium.googlesource.com/chromium/src/+/2d1cc99a86685ba61c84bf7922d234a7744cf625/chrome/browser/download/chrome_download_manager_delegate.cc#396)。新版 `explicitCollision` 专门验证候选补丁拒绝覆盖指定路径，要求原文件散列不变且收到明确的文件已存在错误。未重新运行客体，保留之前的失败原文。普通用户下载时的自动编号仍需在默认行为下独立验收。

第 2 次浏览器下载测试的[宿主截图](download-stale.png)与[CDP 目标及采样时间](download-captures.json)不一致。11:00:03.764 列表显示端口 62160，11:00:04.143 和 11:00:12.653 的窗口截图均显示上一轮 54541，文件内容与 10:59:41.902 的样本相同。11:00:28.314 的样本发生变化。只记录观察到的差异。未同步采集客体合成器、Vulkan 交换链与物理到屏时间，不能据此归因于某一层。
