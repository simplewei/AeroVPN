import SwiftUI
import CryptoKit
import Security

enum VaultError: String, LocalizedError {
    case expired = "请重新登录 Google"
    case login = "请检查 Google 授权或桌面客户端配置"
    case permission = "请启用 Drive API 并允许应用专用存储"
    case key = "钥匙串不可用，或本机没有匹配的恢复码"
    case invalid = "恢复码错误、配置无效或密文已损坏"
    case empty = "该账号还没有 AeroVPN 备份"
    case network = "Drive 请求失败，请检查网络后重试"
    case source = "未找到受支持的 Hiddify 主备配置"
    case conflict = "同步冲突，请选择备份或恢复"
    case verify = "上传后回读校验失败，未替换本机缓存"
    var errorDescription: String? {rawValue}
}

enum Vault {
    static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/AeroVPN")
    static let file = folder.appendingPathComponent("nodes.v1.aes")
    static let prefix = Data("AeroVPN/v1\n".utf8)
    static func generate() -> Data {
        SymmetricKey(size:.bits256).withUnsafeBytes {Data($0)}
    }
    static func query(_ id:String) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"dev.simplewei.AeroVPN.drive.v1",
         kSecAttrAccount as String:id,
         kSecAttrSynchronizable as String:false]
    }
    static func identifier(_ key:Data) -> String {
        Data(SHA256.hash(data:key).prefix(16)).base64EncodedString()
    }
    static func key(_ id:String,quiet:Bool=false) throws -> Data {
        var q=query(id)
        q[kSecReturnData as String]=true
        var item:CFTypeRef?
        guard try KeyAccess.read(q,quiet:quiet,item:&item)==errSecSuccess,
              let bytes=item as? Data, bytes.count==32, identifier(bytes)==id else {throw VaultError.key}
        return bytes
    }
    static func remember(_ key:Data) throws {
        var q=query(identifier(key))
        q[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        q[kSecValueData as String]=key
        let status=SecItemAdd(q as CFDictionary,nil)
        if status==errSecSuccess {return}
        guard status==errSecDuplicateItem,
              try self.key(identifier(key))==key else {throw VaultError.key}
    }
    static func encrypt(_ profile:Data,_ key:Data) throws -> Data {
        guard key.count==32 else {throw VaultError.key}
        let header=prefix+Data(SHA256.hash(data:key).prefix(16))
        let sealed=try AES.GCM.seal(profile,using:SymmetricKey(data:key),authenticating:header)
        guard let combined=sealed.combined else {throw VaultError.invalid}
        return header+combined
    }
    static func lookup(_ box:Data,quiet:Bool=false) throws -> Data {
        guard box.starts(with:prefix),box.count>prefix.count+44 else {throw VaultError.invalid}
        return try key(box.dropFirst(prefix.count).prefix(16).base64EncodedString(),quiet:quiet)
    }
    static func decrypt(_ box:Data,_ key:Data) throws -> Data {
        let header=prefix+Data(SHA256.hash(data:key).prefix(16))
        guard key.count==32,box.count<1048576,box.starts(with:header),
              let sealed=try? AES.GCM.SealedBox(combined:box.dropFirst(header.count)),
              let clear=try? AES.GCM.open(sealed,using:SymmetricKey(data:key),authenticating:header),
              let json=try? JSONSerialization.jsonObject(with:clear) as? [String:Any],
              let routes=json["outbounds"] as? [[String:Any]],routes.count==3,
              routes.first?["type"] as? String=="fallback" else {throw VaultError.invalid}
        for node in routes.dropFirst() {
            guard node["type"] as? String=="vless",let id=node["uuid"] as? String,UUID(uuidString:id) != nil,
                  let tls=node["tls"] as? [String:Any],tls["enabled"] as? Bool==true,
                  tls["insecure"] as? Bool != true else {throw VaultError.invalid}
        }
        return try JSONSerialization.data(withJSONObject:json,options:[.sortedKeys])
    }
    static func cached() throws -> Data {
        let box=try Data(contentsOf:file)
        return try decrypt(box,lookup(box))
    }
    static func save(_ box:Data,_ key:Data) throws {
        _=try decrypt(box,key)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try box.write(to:file,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
    }
    static func engine(_ action:String,input:Data?=nil) throws -> Data {
        guard let path=Bundle.main.path(forResource:"engine",ofType:"pl") else {throw VaultError.source}
        let p=Process(),out=Pipe(),control=Pipe()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/perl")
        p.arguments=[path,action]
        p.standardInput=control
        p.standardOutput=out
        p.standardError=FileHandle.nullDevice
        p.environment=["HOME":NSHomeDirectory(),"PATH":"/usr/bin:/bin:/usr/sbin:/sbin"]
        try p.run()
        if let input { try control.fileHandleForWriting.write(contentsOf:input+Data([10])) }
        let data=out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus==0,!data.isEmpty else {
            if p.terminationStatus==3 {throw VaultError.expired}
            if p.terminationStatus==4 {throw VaultError.network}
            throw action=="export-profile" ? VaultError.source : VaultError.login
        }
        return data
    }
}

struct Drive {
    let token:String
    static let name="aerovpn-v1.aes"
    func call(_ path:String,method:String="GET",body:Data?=nil,type:String?=nil) async throws -> Data {
        guard let url=URL(string:"https://www.googleapis.com/"+path) else {throw VaultError.network}
        var request=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:35)
        request.httpMethod=method
        request.httpBody=body
        request.setValue(type,forHTTPHeaderField:"Content-Type")
        request.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")
        let session=URLSession(configuration:.ephemeral)
        defer {session.finishTasksAndInvalidate()}
        let (data,response)=try await session.data(for:request)
        guard let http=response as? HTTPURLResponse else {throw VaultError.network}
        if http.statusCode==403 {throw VaultError.permission}
        if http.statusCode==401 {throw VaultError.login}
        guard (200...299).contains(http.statusCode),data.count<1048576 else {throw VaultError.network}
        return data
    }
    struct Entry:Decodable {let id:String}
    struct List:Decodable {let files:[Entry]}
    func latest() async throws -> String? {
        var parts=URLComponents()
        parts.queryItems=[
            URLQueryItem(name:"spaces",value:"appDataFolder"),
            URLQueryItem(name:"q",value:"name = '\(Self.name)' and trashed = false"),
            URLQueryItem(name:"orderBy",value:"createdTime desc"),
            URLQueryItem(name:"fields",value:"files(id)"),
            URLQueryItem(name:"pageSize",value:"1")]
        let bytes=try await call("drive/v3/files?"+(parts.percentEncodedQuery ?? ""))
        return try JSONDecoder().decode(List.self,from:bytes).files.first?.id
    }
    func download(_ id:String) async throws -> Data {
        try await call("drive/v3/files/\(id)?alt=media")
    }
    func upload(_ box:Data) async throws -> String {
        let boundary=UUID().uuidString
        let metadata=try JSONSerialization.data(withJSONObject:["name":Self.name,"parents":["appDataFolder"]])
        var body=Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
        body+=metadata
        body+=Data("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        body+=box
        body+=Data("\r\n--\(boundary)--\r\n".utf8)
        let result=try await call("upload/drive/v3/files?uploadType=multipart&fields=id",method:"POST",body:body,type:"multipart/related; boundary=\(boundary)")
        return try JSONDecoder().decode(Entry.self,from:result).id
    }

    func sync(upload:Bool?,code:String,quiet:Bool=false) async throws -> String {
        let drive=self
        let source=try? Vault.engine("export-profile")
        if upload==true && source==nil {throw VaultError.source}
        var remote:Data?
        let remoteID=try await drive.latest()
        if let id=remoteID {remote=try await drive.download(id)}
        if upload==nil && remote==nil {throw VaultError.empty}
        let key:Data
        var generated=false
        if !code.isEmpty {
            guard let raw=Data(base64Encoded:code),raw.count==32 else {throw VaultError.invalid}
            key=raw
        } else if let remote {
            key=try Vault.lookup(remote,quiet:quiet)
        } else if upload==true {
            if FileManager.default.fileExists(atPath:Vault.file.path) {
                key=try Vault.lookup(Data(contentsOf:Vault.file))
            } else {key=Vault.generate();generated=true}
        } else {throw VaultError.empty}
        let defaults=UserDefaults.standard
        func hash(_ bytes:Data) -> String {Vault.identifier(bytes)}
        let cloud=try remote.map {try Vault.decrypt($0,key)}
        let box=try source.map {try Vault.encrypt($0,key)}
        let clear=try box.map {try Vault.decrypt($0,key)}
        let decision=Decision.choose(source:clear.map(hash),cloud:cloud.map(hash),
            oldSource:defaults.string(forKey:"sourceHash"),oldCloud:defaults.string(forKey:"cloudHash"))
        func mark(_ data:Data) {
            defaults.set(clear.map(hash),forKey:"sourceHash")
            defaults.set(hash(data),forKey:"cloudHash")
        }
        if upload==nil && decision == .conflict {throw VaultError.conflict}
        // Only a supplied recovery code or a freshly generated key needs storage.
        if !code.isEmpty || generated {
            try Vault.remember(key)
        }
        if upload==true || (upload==nil && decision == .push) {
            guard let box,let clear else {throw VaultError.source}
            if let remote,cloud==clear {
                try Vault.save(remote,key)
                mark(clear)
                return "配置一致"
            }
            guard try await drive.latest()==remoteID else {throw VaultError.conflict}
            let id=try await drive.upload(box)
            let readback=try await drive.download(id)
            guard readback==box,try Vault.decrypt(readback,key)==clear else {throw VaultError.verify}
            try Vault.save(readback,key)
            mark(clear)
            return "已上传，回读与解密校验通过"
        }
        guard let remote,let cloud else {throw VaultError.empty}
        if upload==nil,let local=try? Data(contentsOf:Vault.file), (try? Vault.decrypt(local,key))==cloud {
            mark(cloud)
            return "已同步"
        }
        try Vault.save(remote,key)
        mark(cloud)
        return "已恢复到离线缓存"
    }
}

struct SyncPanel:View {
    @AppStorage("interfaceLanguage") private var language="system"
    private func tr(_ value:String)->String { localized(value,language) }

    @Environment(\.dismiss) var dismiss
    @State private var code=""
    @ObservedObject var sync:SyncModel
    var busy:Bool {sync.busy}
    @State private var recovery=""
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Label(tr("Google Drive 加密同步"),systemImage:"lock.icloud.fill").font(.title2.bold()).foregroundStyle(Color(red:0,green:0.42,blue:0.34))
            HStack {
                Toggle(tr("自动同步"),isOn:Binding(get:{sync.enabled},set:{sync.setAuto($0)})).toggleStyle(.switch).disabled(!sync.signed)
                Spacer()
                Button(sync.signed ? tr("立即同步") : tr("Google 登录并同步")) {sync.run(nil)}
                if sync.signed {Button(tr("退出登录")){sync.logout()}}
            }.disabled(busy)
            Text(tr("后台无法读取钥匙串时暂停同步。手动同步可能分别请求 Google 令牌和节点密钥。仅上传 AES-256-GCM 密文，恢复时只更新 AeroVPN 缓存。")).fixedSize(horizontal:false,vertical:true)
            SecureField(tr("新设备请粘贴恢复码，本机留空"),text:$code)
            HStack {
                Button(tr("备份本机节点")) {run(true)}.disabled(!code.isEmpty)
                Button(tr("恢复最新备份")) {run(false)}
                Button(recovery.isEmpty ? tr("查看恢复码") : tr("隐藏恢复码")) {
                    if !recovery.isEmpty {recovery="";return}
                    do {recovery=try Vault.lookup(Data(contentsOf:Vault.file)).base64EncodedString()}
                    catch {sync.message="请先在原设备完成备份"}
                }
            }.disabled(busy)
            if !recovery.isEmpty {
                Text(recovery).font(.system(.body,design:.monospaced)).textSelection(.enabled).privacySensitive()
            }
            Text(tr("请把恢复码另存到密码管理器。丢失恢复码和本机钥匙串后无法解密。不要将恢复码发给他人。")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                if busy {ProgressView().controlSize(.small)}
                Text(tr(sync.message)).font(.callout)
                Spacer()
                Button(tr("完成")){dismiss()}.disabled(busy)
            }
        }.padding(24).frame(width:530).interactiveDismissDisabled(busy)
    }
    func run(_ upload:Bool) {
        recovery=""
        sync.run(upload,code:code.trimmingCharacters(in:.whitespacesAndNewlines))
        code=""
    }
}

private let englishUI:[String:String]=[
    "主线":"Primary",
    "备线":"Backup",
    "优先":"Prefer ",
    "  ·  主 / 备首包 ":"  ·  TTFB ",
    "就绪，请断开其他 VPN":"Ready · Disconnect other VPN",
    "正在接管路由":"Starting TUN",
    "全局 TUN":"Global TUN",
    "TUN 失败，请重连原 VPN":"TUN failed · Restore VPN",
    "未启动 TUN 服务":"TUN service unavailable",
    "尚未连接":"Not connected",
    "已断开":"Disconnected",
    "找不到引擎脚本":"Missing engine",
    "请先恢复云端备份":"Restore a backup first",
    "无法启动引擎":"Engine failed to start",
    "缓存载入失败":"Cache unavailable",
    "正在优选线路":"Testing routes",
    "正在启动":"Starting",
    "请先配置 Google 登录":"Set up Google sign-in",
    "授权失败或已取消":"Sign-in canceled",
    "网络错误或授权超时":"Network or sign-in timeout",
    "请检查 API 和 IAM 权限":"Check API permissions",
    "请检查密钥格式和版本":"Check key format",
    "本地端口已占用":"Port already in use",
    "请安装 Hiddify":"Install Hiddify",
    "请检查主备配置":"Check route settings",
    "启动失败，请检查配置":"Check configuration",
    "引擎已退出":"Engine stopped",
    "正在测速":"Speed test",
    "正在验证出口":"Checking exit",
    "失败":"Failed",
    "准备全局模式":"Preparing TUN",
    "未授权全局 TUN":"TUN not authorized",
    "全局 TUN 已连接":"TUN connected",
    "代理已连接":"Proxy connected",
    "出口验证失败":"Exit check failed",
    "同步中":"Syncing",
    "自动同步":"Auto sync",
    "已登录":"Signed in",
    "Google 登录与同步":"Google sign-in & sync",
    "智能选线 · 故障切换":"Smart routing · Failover",
    "主备自动切换":"Automatic failover",
    "出口 IP   ":"Exit IP   ",
    "断开连接":"Disconnect",
    "连接全局 TUN":"Connect TUN",
    "连接代理":"Connect proxy",
    "HTTPS 首包":"HTTPS TTFB",
    "下载速率":"Download",
    "复制地址":"Copy address",
    "节点来源":"Source",
    "本机":"Local",
    "离线缓存":"Cache",
    "智能选线":"Smart routing",
    "启动并行探测共约 1 MiB，之后每 5 分钟复测，每 30 分钟重测吞吐。":"Probes use about 1 MiB at startup. Health checks run every 5 minutes and throughput checks every 30 minutes.",
    "模式":"Mode",
    "代理":"Proxy",
    "全局模式 · 首次连接需系统确认":"Global TUN · System approval on first use",
    "本地代理":"Local proxy",
    "测速 · 5 MB":"Test · 5 MB",
    "检查出口":"Check exit",
    "等待采样":"No samples yet",
    "显示 AeroVPN":"Show AeroVPN",
    "断开":"Disconnect",
    "连接":"Connect",
    "退出":"Quit",
    "请重新登录 Google":"Sign in to Google again",
    "请检查 Google 授权或桌面客户端配置":"Check Google authorization and desktop credentials",
    "请启用 Drive API 并允许应用专用存储":"Enable the Drive API and allow app data access",
    "钥匙串不可用，或本机没有匹配的恢复码":"Keychain locked or recovery key missing",
    "恢复码错误、配置无效或密文已损坏":"Invalid recovery key, profile or ciphertext",
    "该账号还没有 AeroVPN 备份":"No backup for this account",
    "Drive 请求失败，请检查网络后重试":"Drive request failed. Check your connection.",
    "未找到受支持的 Hiddify 主备配置":"No compatible Hiddify profile",
    "同步冲突，请选择备份或恢复":"Sync conflict. Choose backup or restore.",
    "上传后回读校验失败，未替换本机缓存":"Verification failed. Local cache unchanged.",
    "配置一致":"Already up to date",
    "已上传，回读与解密校验通过":"Uploaded and verified",
    "已同步":"Synced",
    "已恢复到离线缓存":"Restored to cache",
    "Google Drive 加密同步":"Encrypted Google Drive sync",
    "立即同步":"Sync now",
    "Google 登录并同步":"Sign in & sync",
    "退出登录":"Sign out",
    "后台无法读取钥匙串时暂停同步。手动同步可能分别请求 Google 令牌和节点密钥。仅上传 AES-256-GCM 密文，恢复时只更新 AeroVPN 缓存。":"Sync pauses when Keychain access is blocked. Manual sync may request access to the Google token and encryption key. Only AES-256-GCM ciphertext is uploaded. Restore updates the AeroVPN cache only.",
    "新设备请粘贴恢复码，本机留空":"Recovery key on new devices only",
    "备份本机节点":"Back up",
    "恢复最新备份":"Restore latest",
    "查看恢复码":"Show recovery key",
    "隐藏恢复码":"Hide recovery key",
    "请先在原设备完成备份":"Back up on the original device first",
    "请把恢复码另存到密码管理器。丢失恢复码和本机钥匙串后无法解密。不要将恢复码发给他人。":"Store your recovery key in a password manager. If you lose both the key and Keychain access, backups cannot be recovered. Never share this key.",
    "完成":"Done",
    "同步已暂停":"Sync paused",
    "Google 已登录":"Google signed in",
    "已退出，保留本机加密缓存":"Signed out. Encrypted cache retained.",
    "钥匙串访问失败":"Keychain access failed",
    "自动同步已暂停":"Auto sync paused",
    "请在浏览器完成首次授权":"Complete sign-in in your browser",
    "正在同步…":"Syncing…",
    "授权已过期，请重新登录":"Access expired. Sign in again.",
    "钥匙串需要确认，同步已暂停。可手动同步":"Keychain access required. Sync paused.",
    "同步未完成，请检查网络或存储权限":"Check your network or storage permissions",
]
func localized(_ text:String,_ language:String)->String {
    let zh = language=="zh" || (language=="system" && (Locale.preferredLanguages.first ?? "").hasPrefix("zh"))
    if zh {return text}
    if let exact=englishUI[text] {return exact}
    let parts=text.components(separatedBy:" · ")
    if parts.count==2,let title=englishUI[parts[0]] {return title+" · "+parts[1]}
    if text.hasPrefix("优先") {
        return text.replacingOccurrences(of:"优先主线",with:"Primary").replacingOccurrences(of:"优先备线",with:"Backup").replacingOccurrences(of:"主 / 备首包",with:"TTFB")
    }
    return text
}
