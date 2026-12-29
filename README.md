# AeroVPN

macOS 个人版 · 0.5 开发预览 · [MIT](LICENSE)

在本机复用 Hiddify Core，运行独立的 HTTP / SOCKS5 代理。仅支持按应用使用，暂未实现系统 VPN、TUN、自动设置系统代理或分流。

## 原生版与 Google Drive

安装 Apple Command Line Tools 后运行 `bash build.sh`，打开 `build/AeroVPN.app`。点击「Google 登录与同步」可备份本机主备节点或从 Drive 恢复到离线缓存。请先阅读 [配置与恢复码指南](GOOGLE.md)。首次离线授权后，原生版可用本机钥匙串保持登录，在运行期间每 5 分钟检查一次变化。网页控制台仅使用本机节点。

## 运行

1. 需要安装在 /Applications 的 Hiddify（本机实测 5.9.15）、系统 Perl 和 curl。当前针对 Wi-Fi en0，要求 Hiddify 配置目录仅有一个 JSON，包含一个 fallback 组和两个按主备排序的 VLESS / WebSocket / TLS 节点，端口 443。其他配置类型暂不支持。
2. 在项目目录执行 `perl AeroVPN.command`。本机已设置执行权限，也可双击 AeroVPN.command。重新克隆后可执行 `chmod +x AeroVPN.command SetupGoogle.command` 恢复双击入口。
3. 点击电源按钮，等待出口验证成功。在目标应用中选 HTTP 或 SOCKS5，填写主机 `127.0.0.1` 和端口 `18789`。支持代理端解析时建议启用。命令行可单独测试

```sh
curl -q --noproxy "" --proxy socks5h://127.0.0.1:18789 https://speed.cloudflare.com/cdn-cgi/trace
```

4. 用电源按钮断开，或用底部按钮退出。关闭网页不停止代理。也可在运行控制台的终端按 Control-C。退出后移除目标应用中的代理设置。

## 工作方式

- 本机模式从 Hiddify 配置读取路由信息，离线模式从加密缓存读取。只提取所需字段，保持 TLS 证书验证。不会改写 Hiddify 配置、系统路由或代理。两个应用可以共存，AeroVPN 自身的出站绑定 en0。原 Hiddify 的直连和分流规则不会导入。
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


本地测试可运行 `perl google.t`，以及 `swiftc -target "$(uname -m)-apple-macosx13.0" -parse-as-library Drive.swift Sync.swift VaultTests.swift -o /tmp/aero-tests && /tmp/aero-tests`。
