# AeroVPN

[English](README.md) · 简体中文

右上角语言菜单支持跟随系统、简体中文和英文。

macOS 个人版 · 0.6.1 开发预览 · [MIT](LICENSE)

在本机复用 Hiddify Core，运行独立的 HTTP / SOCKS5 代理。SwiftUI 版增加智能选线和实验性全局 TUN。网页端继续使用固定主备代理。

## 智能选线与全局 TUN

- 开启智能选线时，通过两个隔离的本地端口分别跑 Cloudflare HTTPS 下载。启动和每 30 分钟各下载两份 512 KiB，使用首包时间加四倍正文时间估算 2 MiB 下载耗时。每 5 分钟另用两份 4 KiB 进行轻量检测。预计改善超过 15% 或当前线路探测失败时切换，两条均失败则保留原优先级。小样本不保证大文件吞吐。面板显示优先级和探测首包，实际连接可能自动故障转移。
- 路由控制器只绑定回环随机端口，每次运行独立生成认证令牌。只切换新连接。关闭智能选线会使用固定主备顺序。
- 启用 TUN 需要 Hiddify 5.9.15 的系统组件和本机管理员权限。在原生版选择「全局 TUN」，点击「连接全局 TUN」。首次使用时在 macOS 系统对话框确认。等出现就绪提示再断开之前的 VPN。请勿同时运行多个全局 VPN，切换前确保可以在本机恢复网络。不要将密码发给任何人。
- 应用使用系统安装的 Hiddify Core 建立临时 IPv4 / IPv6 TUN，通过 SOCKS5 转发到应用。不会把节点密钥送给管理员进程。点击「断开连接」停止全局模式，退出应用终止本次会话的临时管理员进程。重新打开后需要再次确认。没有安装常驻服务，没有断网保护，退出后流量可能直连。
- 这是基于路由的实验性 TUN，未使用 Apple Network Extension。更具体的局域网路由、应用绑定的接口及部分系统 DNS 可能绕过 TUN。只对进入隧道的 53 端口流量使用加密 DNS，不保证所有流量无泄漏。不会导入 Hiddify 分流规则。

## 原生版与 Google Drive

安装 Apple Command Line Tools 后运行 `bash build.sh`，打开 `build/AeroVPN.app`。点击「Google 登录与同步」可备份本机主备节点或从 Drive 恢复到离线缓存。请先阅读 [配置与恢复码指南](GOOGLE.zh-CN.md)。首次离线授权后，原生版可用本机钥匙串保持登录，在运行期间每 5 分钟检查一次变化。网页控制台仅使用本机节点。

## 运行

1. 需要安装在 /Applications 的 Hiddify（本机实测 5.9.15）、系统 Perl 和 curl。当前针对 Wi-Fi en0，要求 Hiddify 配置目录仅有一个 JSON，包含一个 fallback 组和两个按主备排序的 VLESS / WebSocket / TLS 节点，端口 443。其他配置类型暂不支持。
2. 在项目目录执行 `perl AeroVPN.command`。本机已设置执行权限，也可双击 AeroVPN.command。重新克隆后可执行 `chmod +x AeroVPN.command SetupGoogle.command` 恢复双击入口。
3. 点击电源按钮，等待出口验证成功。在目标应用中选 HTTP 或 SOCKS5，填写主机 `127.0.0.1` 和端口 `18789`。支持代理端解析时建议启用。命令行可单独测试

```sh
curl -q --noproxy "" --proxy socks5h://127.0.0.1:18789 https://speed.cloudflare.com/cdn-cgi/trace
```

4. 用电源按钮断开，或用底部按钮退出。关闭网页不停止代理。也可在运行控制台的终端按 Control-C。退出后移除目标应用中的代理设置。

## 工作方式

- 本机模式从 Hiddify 配置读取路由信息，离线模式从加密缓存读取。只提取所需字段，保持 TLS 证书验证。本地代理模式不会改写 Hiddify 配置、系统路由或代理。此模式下两个应用可以共存，AeroVPN 自身的出站绑定 en0。原 Hiddify 的直连和分流规则不会导入。
- 临时目录权限 0700，运行配置 0600，监听就绪后删除。禁用核心日志。原始配置仍由 Hiddify 管理。强制杀死启动中的进程可能留下临时文件。
- 代理仅监听回环地址，无代理密码，限可信单用户环境。网页控制接口检查 Host、Origin 和随机请求令牌，不能防御本机恶意进程。
- 连接时和控制台可见期间每分钟经代理访问 Cloudflare trace，显示最近一次验证结果。HTTPS 首包包含连接、握手和服务响应时间。手动测速每次下载 5 MB，显示全程平均 Mbps。主备切换由核心负责，已建立的连接可能需要重试。
- 两个前端共用一个端口，请勿同时启动。启动失败请检查端口、Wi-Fi 和配置格式。

## 测试与原生版

关闭 AeroVPN 后运行以下测试。第二个命令仅在临时配置内将主节点指向不可用的回环端口，从而验证备用节点。

```sh
perl engine.pl test
perl engine.pl test-backup
```

SwiftUI 窗口与菜单栏版需要 Apple Command Line Tools。原生版提供动态纸飞机、连接状态和最近 20 次成功采样的趋势图。安装完成后执行 `bash build.sh`，再打开 `build/AeroVPN.app`。仅供本机临时签名使用，未公证。


选线与 TUN 模板测试运行 `perl routes.t`。本地测试可运行 `perl google.t`，以及 `swiftc -target "$(uname -m)-apple-macosx13.0" -parse-as-library Drive.swift Sync.swift VaultTests.swift -o /tmp/aero-tests && /tmp/aero-tests`。
