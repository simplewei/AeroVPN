import SwiftUI
import Security
import CryptoKit
import LocalAuthentication

// Suppress both file-keychain ACL dialogs and LocalAuthentication UI.
// Keep the legacy setting scoped to a synchronous Security call.
enum KeyAccess {
    static func perform<T>(_ quiet:Bool,_ body:() throws -> T) throws -> T {
        if !quiet {return try body()}
        var previous=DarwinBoolean(false)
        guard SecKeychainGetUserInteractionAllowed(&previous)==errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false)==errSecSuccess else {throw VaultError.key}
        defer {_ = SecKeychainSetUserInteractionAllowed(previous.boolValue)}
        return try body()
    }
    static func read(_ query:[String:Any],quiet:Bool,item:inout CFTypeRef?) throws -> OSStatus {
        var q=query
        if quiet {
            let context=LAContext()
            context.interactionNotAllowed=true
            q[kSecUseAuthenticationContext as String]=context
        }
        return try perform(quiet){SecItemCopyMatching(q as CFDictionary,&item)}
    }
}

struct Grant: Codable {
    let access:String
    let refresh:String?
}

enum Login {
    static var query:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"dev.simplewei.AeroVPN.oauth",
         kSecAttrAccount as String:"drive",kSecAttrSynchronizable as String:false]
    }
    static func stored(quiet:Bool) throws -> Data? {
        var q=query
        q[kSecReturnData as String]=true
        var result:CFTypeRef?
        let status=try KeyAccess.read(q,quiet:quiet,item:&result)
        if status==errSecItemNotFound {return nil}
        guard status==errSecSuccess,let data=result as? Data,!data.isEmpty else {throw VaultError.key}
        return data
    }
    static func save(_ token:String) throws {
        var q=query
        let values=[kSecValueData as String:Data(token.utf8)]
        q[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        q[kSecValueData as String]=Data(token.utf8)
        let status=SecItemAdd(q as CFDictionary,nil)
        if status==errSecDuplicateItem {
            guard SecItemUpdate(query as CFDictionary,values as CFDictionary)==errSecSuccess else {throw VaultError.key}
        } else if status != errSecSuccess {throw VaultError.key}
    }
    static func forget() throws {
        let result=SecItemDelete(query as CFDictionary)
        guard result==errSecSuccess || result==errSecItemNotFound else {throw VaultError.key}
    }
    static func drive(interactive:Bool,quiet:Bool) throws -> Drive {
        let saved=try stored(quiet:quiet)
        if saved==nil && !interactive {throw VaultError.login}
        let bytes=try Vault.engine(saved==nil ? "drive-auth":"drive-refresh",input:saved)
        let grant=try JSONDecoder().decode(Grant.self,from:bytes)
        if let token=grant.refresh,!token.isEmpty {try KeyAccess.perform(quiet){try save(token)}}
        else if saved==nil {throw VaultError.login}
        return Drive(token:grant.access)
    }
}

enum Decision:Equatable {
    case push, pull, unchanged, conflict
    static func choose(source:String?,cloud:String?,oldSource:String?,oldCloud:String?) -> Self {
        if cloud==nil {return .conflict}
        if source==cloud {return .unchanged}
        if source==nil {return .pull}
        guard let oldSource,let oldCloud else {return .conflict}
        if source==oldSource {return .pull}
        return cloud==oldCloud ? .push : .conflict
    }
}

@MainActor final class SyncModel:ObservableObject {
    @Published var busy=false
    @Published var signed=UserDefaults.standard.bool(forKey:"signed")
    @Published var enabled=UserDefaults.standard.bool(forKey:"automatic")
    @Published var message="同步已暂停"
    private var timer:Timer?
    init() {
        if signed {message="Google 已登录"}
        timer=Timer.scheduledTimer(withTimeInterval:300,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.automatic() }
        }
        Task {automatic()}
    }
    func automatic() {
        if signed && enabled && !busy {run(nil,quiet:true)}
    }
    func logout() {
        guard !busy else {return}
        do {
            try Login.forget()
            enabled=false
            signed=false
            for k in ["signed","automatic","sourceHash","cloudHash"] {UserDefaults.standard.removeObject(forKey:k)}
            message="已退出，保留本机加密缓存"
        } catch {message="钥匙串访问失败"}
    }
    func setAuto(_ value:Bool) {
        enabled=value
        UserDefaults.standard.set(value,forKey:"automatic")
        if value {run(nil)} else {message="自动同步已暂停"}
    }
    func run(_ upload:Bool?,code:String="",quiet:Bool=false) {
        guard !busy else {return}
        busy=true
        let interactive = !signed
        message=interactive ? "请在浏览器完成首次授权" : "正在同步…"
        Task {
            do {
                let drive=try await Task.detached {try Login.drive(interactive:interactive,quiet:quiet)}.value
                signed=true
                UserDefaults.standard.set(true,forKey:"signed")
                if interactive && upload==nil {
                    enabled=true
                    UserDefaults.standard.set(true,forKey:"automatic")
                }
                let result=try await Task.detached {try await drive.sync(upload:upload,code:code,quiet:quiet)}.value
                message=result+" · "+Date.now.formatted(date:.omitted,time:.shortened)
            } catch VaultError.expired {
                busy=false
                if quiet {
                    setAuto(false)
                    try? KeyAccess.perform(true){try Login.forget()}
                    signed=false
                    for k in ["signed","sourceHash","cloudHash"] {UserDefaults.standard.removeObject(forKey:k)}
                } else {logout()}
                message="授权已过期，请重新登录"
            } catch let e as VaultError {
                if e == .login && !interactive {signed=false;UserDefaults.standard.set(false,forKey:"signed")}
                if e == .key {
                    setAuto(false)
                    message="钥匙串需要确认，同步已暂停。可手动同步"
                } else {message=e.rawValue}
            } catch {message="同步未完成，请检查网络或存储权限"}
            busy=false
        }
    }
}
