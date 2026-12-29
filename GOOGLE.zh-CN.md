# Google Drive 加密同步

原生版 0.5 支持持久登录、自动同步及手动备份与恢复。启用同一 Google Cloud 项目的 Google Drive API，使用标准配额，无需为此绑定结算账号。应用只请求 openid 和 https://www.googleapis.com/auth/drive.appdata。它看不到普通网盘文件。

## 初次配置

1. 在 [Google Cloud](https://console.cloud.google.com/) 选择自己的项目，启用 [Google Drive API](https://console.cloud.google.com/apis/library/drive.googleapis.com)。
2. 在 [Google Auth Platform](https://console.cloud.google.com/auth/overview) 设置应用名、支持邮箱和受众，个人测试可使用 External 测试模式，将自己的 Google 账号添加为测试用户。核对客户端属于自己的项目后再授权。
3. 创建桌面应用 OAuth 客户端，下载 JSON。在项目目录运行 `perl SetupGoogle.command`，拖入该文件并回车。配置存放在 `~/Library/Application Support/AeroVPN/google.json`，不要将文件内容放入仓库。已安装的 0.3 桌面客户端可沿用原配置。
4. 运行 `bash build.sh`，打开 `build/AeroVPN.app`。进入「Google 登录与同步」，点击「Google 登录并同步」，用备份所属账号完成一次离线授权。若云端为空，请手动点击「备份本机节点」。上传后程序会自动下载并解密比对。
5. 在私密环境点击「查看恢复码」，保存到可信密码管理器，随后隐藏。恢复码是随机 256 位密钥的 Base64 编码。请勿发送给任何人。同一 Mac 的钥匙串可解锁缓存，重装、重新签名后可能需要重新授权访问钥匙串。

## 恢复和连接

新设备需安装同版本 Hiddify Core 和 AeroVPN，导入同一项目的桌面 OAuth JSON。粘贴恢复码，点「恢复最新备份」，登录同一个 Google 账号。在主窗口选择「离线缓存」并连接。无需依赖原 Hiddify 配置文件或在连接时访问 Google。若在原设备恢复，恢复码可留空。

## 范围与限制

- 备份仅包含客户端实际使用的两个 VLESS / WS / TLS 节点、凭据和主备顺序。没有上传订阅、原始配置、OAuth 客户端文件、访问令牌、恢复码或其他应用设置。当前客户端没有导入 Hiddify 的系统分流规则。
- 本机通过 CryptoKit AES-256-GCM 加密。云端与本机缓存只保存密文和格式头（含密钥指纹），钥匙串不随 iCloud 同步。Google 可以看到文件大小和时间。丢失所有钥匙串副本及恢复码后无法解密。撤销 Google 授权不会删除缓存。
- 刷新令牌保存在本机钥匙串。首次通过「Google 登录并同步」授权会开启自动同步，可随时暂停。仅用手动备份或恢复登录后可单独打开开关。退出登录会移除本机刷新令牌并停止同步，保留加密缓存。
- 自动同步在应用启动及运行期间每 5 分钟执行。以首次一致或手动选择的结果为基准，本机 Hiddify 节点改变则上传，云端改变则恢复至 AeroVPN 离线缓存，不改写 Hiddify 或替换运行中的连接。双方都改动或首次内容不同会提示冲突，请手动选择备份或恢复。切换来源须断开 AeroVPN。
- Google 外部测试模式下，Drive [刷新令牌通常 7 天过期](https://developers.google.com/identity/protocols/oauth2#expiration)。正式模式仍可能因撤销或长期不使用等原因需要重新登录。
- 修改后重新备份会创建一个版本，保留旧版本，默认按创建时间恢复最新版本。内容相同时不重复上传。请避免多台设备同时写入。
- 通过 [Google 账号](https://myaccount.google.com/connections) 管理授权。[Drive 专用应用目录说明](https://developers.google.com/workspace/drive/api/guides/appdata)。

- 0.5.1 起后台同步禁用钥匙串交互，遇到访问限制会暂停。手动同步时 macOS 可能分别提示访问 Google 刷新令牌和备份密钥。请核对应用及项目名称，无法确认时拒绝。无需关闭钥匙串保护。临时签名的应用重新编译后可能需要再次授权。
