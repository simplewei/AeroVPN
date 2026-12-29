import SwiftUI
import CryptoKit
import Security

enum VaultError: String, LocalizedError {
    case login = "请检查 Google 授权或桌面客户端配置"
    case permission = "请启用 Drive API 并允许应用专用存储"
    case key = "钥匙串不可用，或本机没有匹配的恢复码"
    case invalid = "恢复码错误、配置无效或密文已损坏"
    case empty = "该账号还没有 AeroVPN 备份"
    case network = "Drive 请求失败，请检查网络后重试"
    case source = "未找到受支持的 Hiddify 主备配置"
    case conflict = "已有不同恢复码的备份，请先恢复"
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
    static func key(_ id:String) throws -> Data {
        var q=query(id)
        q[kSecReturnData as String]=true
        var item:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&item)==errSecSuccess,
              let bytes=item as? Data, bytes.count==32, identifier(bytes)==id else {throw VaultError.key}
        return bytes
    }
    static func remember(_ key:Data) throws {
        var q=query(identifier(key))
        q[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        q[kSecValueData as String]=key
        let status=SecItemAdd(q as CFDictionary,nil)
        guard status==errSecSuccess || status==errSecDuplicateItem,
              try self.key(identifier(key))==key else {throw VaultError.key}
    }
    static func encrypt(_ profile:Data,_ key:Data) throws -> Data {
        guard key.count==32 else {throw VaultError.key}
        let header=prefix+Data(SHA256.hash(data:key).prefix(16))
        let sealed=try AES.GCM.seal(profile,using:SymmetricKey(data:key),authenticating:header)
        guard let combined=sealed.combined else {throw VaultError.invalid}
        return header+combined
    }
    static func lookup(_ box:Data) throws -> Data {
        guard box.starts(with:prefix),box.count>prefix.count+44 else {throw VaultError.invalid}
        return try key(box.dropFirst(prefix.count).prefix(16).base64EncodedString())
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
        try remember(key)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try box.write(to:file,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
    }
    static func engine(_ action:String) throws -> Data {
        guard let path=Bundle.main.path(forResource:"engine",ofType:"pl") else {throw VaultError.source}
        let p=Process(),out=Pipe(),control=Pipe()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/perl")
        p.arguments=[path,action]
        p.standardInput=control
        p.standardOutput=out
        p.standardError=FileHandle.nullDevice
        p.environment=["HOME":NSHomeDirectory(),"PATH":"/usr/bin:/bin:/usr/sbin:/sbin"]
        try p.run()
        let data=out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus==0,!data.isEmpty else {
            throw action=="drive-auth" ? VaultError.login : VaultError.source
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

    static func sync(upload:Bool,code:String) async throws -> String {
        let source=upload ? try Vault.engine("export-profile") : nil
        let drive=Drive(token:String(decoding:try Vault.engine("drive-auth"),as:UTF8.self))
        var remote:Data?
        if let id=try await drive.latest() {remote=try await drive.download(id)}
        let key:Data
        if !code.isEmpty {
            guard let raw=Data(base64Encoded:code),raw.count==32 else {throw VaultError.invalid}
            key=raw
        } else if let remote {
            key=try Vault.lookup(remote)
        } else if upload {
            if FileManager.default.fileExists(atPath:Vault.file.path) {
                key=try Vault.lookup(Data(contentsOf:Vault.file))
            } else {key=Vault.generate()}
        } else {throw VaultError.empty}
        if let remote { _=try Vault.decrypt(remote,key) }
        if let source {
            let box=try Vault.encrypt(source,key)
            let clear=try Vault.decrypt(box,key)
            if let remote,try Vault.decrypt(remote,key)==clear {
                try Vault.save(remote,key)
                return "配置一致，已更新本机缓存"
            }
            try Vault.remember(key)
            let id=try await drive.upload(box)
            let readback=try await drive.download(id)
            guard readback==box,try Vault.decrypt(readback,key)==clear else {throw VaultError.verify}
            try Vault.save(readback,key)
            return "已上传，回读与解密校验通过"
        }
        guard let remote else {throw VaultError.empty}
        try Vault.save(remote,key)
        return "已恢复，可选择离线缓存连接"
    }
}

struct SyncPanel:View {
    @Environment(\.dismiss) var dismiss
    @State private var code=""
    @State private var message="首次备份将自动生成恢复码"
    @State private var busy=false
    @State private var recovery=""
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Label("Google Drive 加密同步",systemImage:"lock.icloud.fill").font(.title2.bold()).foregroundStyle(.cyan)
            Text("备份本机 Hiddify 主备节点及凭据。仅上传 AES-256-GCM 密文，恢复时只更新 AeroVPN 缓存。").fixedSize(horizontal:false,vertical:true)
            SecureField("新设备请粘贴恢复码，本机留空",text:$code)
            HStack {
                Button("备份本机节点") {run(true)}.disabled(!code.isEmpty)
                Button("恢复最新备份") {run(false)}
                Button(recovery.isEmpty ? "查看恢复码" : "隐藏恢复码") {
                    if !recovery.isEmpty {recovery="";return}
                    do {recovery=try Vault.lookup(Data(contentsOf:Vault.file)).base64EncodedString()}
                    catch {message="请先在原设备完成备份"}
                }
            }.disabled(busy)
            if !recovery.isEmpty {
                Text(recovery).font(.system(.body,design:.monospaced)).textSelection(.enabled).privacySensitive()
            }
            Text("请把恢复码另存到密码管理器。丢失恢复码和本机钥匙串后无法解密。不要将恢复码发给他人。").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                if busy {ProgressView().controlSize(.small)}
                Text(message).font(.callout)
                Spacer()
                Button("完成"){dismiss()}.disabled(busy)
            }
        }.padding(24).frame(width:470).interactiveDismissDisabled(busy)
    }
    func run(_ upload:Bool) {
        busy=true
        recovery=""
        let input=code.trimmingCharacters(in:.whitespacesAndNewlines)
        code=""
        message="请在浏览器完成 Google 授权"
        Task {
            do {message=try await Task.detached {try await Drive.sync(upload:upload,code:input)}.value}
            catch let error as VaultError {message=error.rawValue}
            catch {message="同步失败，请检查网络和本机存储"}
            busy=false
        }
    }
}
