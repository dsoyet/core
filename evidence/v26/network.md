# V2.6 Chromium 网络复验

九包 V2 只读层和空白数据种子的独立子盘，原 V1 QEMU，Chromium 162.0.8246.0（1783273）。安装后做一次原地重启，再做两次浏览器冷启动。见[两轮 CDP、令牌和生命周期记录](network.json)。

## 根因与范围

普通防火墙的 WF 子层允许出站，但原镜像的同一次 WFP 丢弃事件中，APP_ISOLATION 子层选择 UWP Default Outbound Block Rule。令牌具有 internetClient 和 privateNetwork，网络服务 AppContainer 的当前及原始网络配置文件 ID 都是 0。对照 TCP 443 出站筛选器，完整 Windows 在此子层有 InternetClient Default Rule，要求两项 ID 都为 1。该九包客体只见默认阻止，缺少匹配许可。参见[微软 UWP 连通性说明](https://learn.microsoft.com/windows/security/operating-system-security/network-security/windows-firewall/troubleshooting-uwp-firewall)及 [Chromium broker 判断](https://chromium.googlesource.com/chromium/src/+/2d1cc99a86685ba61c84bf7922d234a7744cf625/services/network/broker_helper_win.cc)。

只在 WinVOS 客体上用标准 WFP 事务安装三个持久的软许可。仅限 ALE_AUTH_CONNECT_V4、未分类网络、非回环、固定 chrome.exe 路径、实测 Network Service 包 SID、与正常系统相同的 InternetClient 访问描述符。只含 TCP 80、443 和 UDP 443。没有更改已有筛选器、宿主安全配置、浏览器选项或全局策略。未覆盖 IPv6 和任意非标准公网端口。更换 Chrome 路径或版本时重新核验令牌。按 [WFP 仲裁规则](https://learn.microsoft.com/windows/win32/fwp/filter-arbitration)，独立 WF 子层仍可阻止连接。自动审批拒绝了额外的临时拒绝规则对照，未实测该负控。

## 复验

- 新的独立候选盘可用 `pwsh -File scripts/vm.ps1 provision -V2 -BrowserNetwork`。旧构建流程默认不安装。安装器不留在镜像内，管理员可在客体重新复制编译出的 browser-net.exe 后执行 remove，按三个固定 GUID 删除。此次在实验子盘调用相同的安装函数，重复安装、卸载、重装及重启实测数量依次为 3、0、3、3。
- 在隔离的 V2 lab 实例执行 `task v26:test-network`。CDP 仅经 SSH 转发，来宾网络进程实际低完整性 4096。两次均验证 example.com 的 IPv4 解析、HTTPS 200、JS Fetch 200、证书错误 ERR_CERT_DATE_INVALID、随机 .invalid 名称 ERR_NAME_NOT_RESOLVED、Network 响应和失败事件。HTTP/1.1 200 与 WebSocket 回显示例通过 QEMU 网关访问仅监听宿主回环的临时服务，走 Chromium 本身的私网 broker，未单独验证公网明文端口。浏览器正常退出，剩余进程为零。
