# 用 Google 登录获取 AeroVPN 节点凭据

这是可选功能。未配置时可继续使用「本机 Hiddify」。AeroVPN 不代建项目、绑定账单、上传或改写密钥。准备工作需在自己的 Google Cloud 账号内完成。

## 一次性设置

1. 在 [Google Cloud](https://console.cloud.google.com/) 选择或创建个人项目，确认[费用](https://cloud.google.com/secret-manager/pricing)和账单要求，启用 [Secret Manager API](https://console.cloud.google.com/apis/library/secretmanager.googleapis.com)。
2. 在 [Google Auth Platform](https://console.cloud.google.com/auth/overview) 设置品牌和受众。个人测试可选 External 测试模式，将实际用于连接的 Google 账号添加为测试用户。在数据访问权限里配置 `https://www.googleapis.com/auth/cloud-platform`，创建类型为「桌面应用」的 OAuth 客户端，下载 JSON。不要使用服务账号文件、网页客户端或别人的 OAuth 客户端。
3. 运行 `perl SetupGoogle.command`，把下载的 JSON 文件拖进终端并回车。程序只保留桌面客户端的项目 ID、客户端 ID 和客户端密钥，存放于 `~/Library/Application Support/AeroVPN/google.json`，权限 0600。请妥善保管原下载文件，不要粘贴内容到聊天、工单或 GitHub。替换配置前先移走该文件。
4. 在同一项目的 [Secret Manager](https://console.cloud.google.com/security/secret-manager) 创建名称为 `aerovpn-vless` 的密钥，值为两个节点共用的 VLESS UUID 纯文本。请在官方控制台私下录入，避免写到命令历史。不要放入整个订阅或服务器私钥。
5. 在该密钥的权限页只给专用登录账号授予 **Secret Manager Secret Accessor**（`roles/secretmanager.secretAccessor`）。如组织要求配额项目权限，请按管理员指引处理。OAuth 的 cloud-platform 授权覆盖账号现有的 Google Cloud IAM 权限。建议使用没有其他项目权限的专用账号，避免使用项目所有者登录客户端。
6. 打开 AeroVPN，确认本机 Hiddify 的两个目标和 TLS 配置可信，再选择「Google 登录」。默认取 latest，也可输入数字版本。点击电源并在 120 秒内完成系统浏览器授权，返回客户端查看出口验证结果。Google 在隧道建立前必须可访问。

## 更新、断开和撤销

- 在 Google 控制台添加版本，先按数字版本验证，再决定是否保留旧版本。latest 指最近创建的版本，停用这一版本不会自动回退。服务器也需要接受相应 UUID。指定旧版本可在旧凭据仍有效时恢复。
- 每次连接都需重新授权。使用随机回环端口、OAuth 授权码、state 和 PKCE S256。令牌不持久化，没有后台同步。断开停止当前核心，在 [Google 账号](https://myaccount.google.com/connections) 可撤销授权。禁用密钥不能立即终止已建立的连接。
- 云端模式仍读取本机 Hiddify 主备路由，并用同一个云端 UUID 替换两个出站的运行时凭据。原始 Hiddify 文件及其中的本地凭据不变。运行时配置的短暂落盘与清理方式见 README。
- 未授权、密钥禁用、格式不合法或超时将停止连接。请检查 API、测试用户、账号权限和版本，或手动切回本机模式。

## 验证范围

`perl google.t` 使用临时目录和模拟响应，覆盖配置导入、回调与凭据校验。实际 Google 登录、IAM 和云端访问需使用自己的项目另行验证。

[Google 桌面 OAuth 文档](https://developers.google.com/identity/protocols/oauth2/native-app) · [Secret Manager 版本读取接口](https://cloud.google.com/secret-manager/docs/reference/rest/v1/projects.secrets.versions/access)
