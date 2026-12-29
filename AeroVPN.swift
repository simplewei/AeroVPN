import SwiftUI
import AppKit

let endpoint = "127.0.0.1:18789"

struct Reading {
    var ip = "—"
    var firstByte = "—"
    var speed = "—"
}

func aeroInterface() -> Bool {
    var list:UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list)==0,let first=list else {return false}
    defer {freeifaddrs(first)}
    var cursor:UnsafeMutablePointer<ifaddrs>?=first
    while let ptr=cursor {
        let entry=ptr.pointee
        cursor=entry.ifa_next
        guard let addr=entry.ifa_addr,addr.pointee.sa_family==AF_INET,
              String(cString:entry.ifa_name).hasPrefix("utun") else {continue}
        var host=[CChar](repeating:0,count:Int(NI_MAXHOST))
        if getnameinfo(addr,socklen_t(addr.pointee.sa_len),&host,socklen_t(host.count),nil,0,NI_NUMERICHOST)==0,
           String(cString:host)=="172.29.252.1" {return true}
    }
    return false
}

func measure(download: Bool,global:Bool=false) -> Reading? {
    let curl = Process()
    let pipe = Pipe()
    curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
    curl.arguments = ["-q","-fsS","--max-time","25"] + (global ? ["--noproxy","*"] : ["--noproxy","","--proxy","http://"+endpoint]) + (download
        ? ["-o", "/dev/null", "-w", "%{size_download} %{speed_download}", "https://speed.cloudflare.com/__down?bytes=5000000"]
        : ["-w", "\nttfb=%{time_starttransfer}\n", "https://speed.cloudflare.com/cdn-cgi/trace"])
    curl.standardOutput = pipe
    curl.standardError = FileHandle.nullDevice
    do { try curl.run() } catch { return nil }
    let result = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    curl.waitUntilExit()
    guard curl.terminationStatus == 0 else { return nil }
    if download {
        let parts = result.split(separator: " ")
        guard parts.count == 2, parts[0] == "5000000", let rate = Double(parts[1]) else { return nil }
        return Reading(speed: String(format: "%.1f Mbps", rate * 8e-6))
    }
    let lines = result.split(separator: "\n")
    guard let ip = lines.first(where: { $0.hasPrefix("ip=") }),
          let time = lines.first(where: { $0.hasPrefix("ttfb=") }),
          let seconds = Double(time.dropFirst(5)) else { return nil }
    return Reading(ip: String(ip.dropFirst(3)), firstByte: "\(Int(seconds * 1000)) ms")
}

@MainActor
final class Tunnel: ObservableObject {
    @Published var delays = [Double]()
    @Published var rates = [Double]()
    @Published var smart=true
    @Published var global=false
    @Published var routeInfo=""
    private var updates:Task<Void,Never>?
    func applyRoute(_ line:String) {
        let fields=line.split(whereSeparator:{$0.isWhitespace})
        guard fields.count==4 else {return}
        let preferred=fields[1]=="0" ? "主线" : "备线"
        routeInfo="优先"+preferred+"  ·  主 / 备首包 "+fields[2]+" / "+fields[3]+" ms"
    }
    @Published var wantsGlobal=false
    @Published var stage=""
    private var requested=false
    private var ticks=0
    private var bridgeState:String {
        (try? String(contentsOfFile:"/private/var/run/aerovpn-\(getpid())/state",encoding:.utf8))?
            .trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
    }
    // Fixed build-time script. Shell arguments are the GUI's PID and UID only.
    private func authorizeBridge() -> Bool {
        if !bridgeState.isEmpty {return true}
        let escaped=tunDriver.replacingOccurrences(of:"'",with:"'\\''")
        let shell="/bin/sh -c '\(escaped)' aero \(getpid()) \(getuid()) </dev/null >/dev/null 2>&1 &"
        let literal=shell.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\"",with:"\\\"").replacingOccurrences(of:"\n",with:"\\n")
        var error:NSDictionary?
        let script=NSAppleScript(source:"do shell script \"\(literal)\" with administrator privileges")
        return script?.executeAndReturnError(&error) != nil && error==nil
    }
    private func pollBridge() {
        guard wantsGlobal && requested else {return}
        ticks+=1
        let phase=bridgeState
        switch phase {
        case "ready": stage="就绪，请断开其他 VPN"
        case "starting": stage="正在接管路由"
        case "active": stage="全局 TUN"
        case "failed": stop(); status="TUN 失败，请重连原 VPN"
        default:
            if ticks>12 {stop(); status="未启动 TUN 服务"}
        }
    }
    @Published var cached = false
    @Published var status = "尚未连接"
    @Published var reading = Reading()
    @Published var running = false
    @Published var verified = false
    @Published var busy = false
    @Published var copied = false
    private var engine: Process?
    private var input: Pipe?
    private var monitor: Task<Void, Never>?

    func stop() {
        updates?.cancel()
        stage=""; requested=false; ticks=0
        global=false
        routeInfo=""
        monitor?.cancel()
        engine = nil
        try? input?.fileHandleForWriting.close()
        input = nil
        running = false
        verified = false
        busy = false
        copied = false
        status = "已断开"
        reading = Reading()
    }

    func toggle() {
        if running { stop(); return }
        let p = Process(), output = Pipe(), control = Pipe()
        guard let path = Bundle.main.path(forResource: "engine", ofType: "pl") else {
            status = "找不到引擎脚本"
            return
        }
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [path, cached ? "cached" : "serve", "en0", smart ? "adaptive":"fixed",wantsGlobal ? "global":"local"]
        p.standardInput = control
        p.standardOutput = output
        p.standardError = output
        p.environment = ["HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        var payload:Data?
        if cached {
            do {payload=try Vault.cached()+Data([10])}
            catch {status="请先恢复云端备份";return}
        }
        do { try p.run() } catch { status = "无法启动引擎"; return }
        if let payload {
            do {try control.fileHandleForWriting.write(contentsOf:payload)}
            catch {try? control.fileHandleForWriting.close();status="缓存载入失败";return}
        }
        input = control
        engine = p
        delays = []; rates = []
        running = true
        busy = true
        status = smart ? "正在优选线路" : "正在启动"
        monitor = Task {
            let reply = await Task.detached {
                String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
            }.value
            guard engine === p else { return }
            guard reply.hasPrefix("READY") else {
                stop()
                switch reply.split(separator: "\n").first {
                case "setup": status = "请先配置 Google 登录"
                case "auth", "denied": status = "授权失败或已取消"
                case "network", "timeout": status = "网络错误或授权超时"
                case "permission": status = "请检查 API 和 IAM 权限"
                case "missing", "format", "version": status = "请检查密钥格式和版本"
                case "port": status = "本地端口已占用"
                case "core": status = "请安装 Hiddify"
                case "profile", "fallback", "node": status = "请检查主备配置"
                default: status = "启动失败，请检查配置"
                }
                return
            }
            applyRoute(reply)
            updates=Task {
                while engine === p {
                    let update=await Task.detached {output.fileHandleForReading.availableData}.value
                    guard !update.isEmpty,engine === p else {return}
                    applyRoute(String(decoding:update,as:UTF8.self))
                }
            }
            busy = false
            var count = 0
            while engine === p {
                if !p.isRunning { stop(); status = "引擎已退出"; return }
                pollBridge()
                guard engine === p else {return}
                let active=wantsGlobal && aeroInterface()
                if active != global {
                    global=active
                    verified=false
                    count=0
                }
                if count % 60 == 0 && !busy { probe() }
                count += 1
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func probe(download: Bool = false) {
        guard let p = engine, !busy else { return }
        busy = true
        status = download ? "正在测速" : "正在验证出口"
        Task {
            let useTUN=global
            let r = await Task.detached { measure(download: download,global:useTUN) }.value
            guard engine === p, p.isRunning else { return }
            busy = false
            if useTUN != global {probe();return}
            if download {
                if let n=r?.speed.split(separator:" ").first.flatMap({Double($0)}) { rates=Array((rates+[n]).suffix(20)) }
                reading.speed = r?.speed ?? "失败"
            } else {
                if let n=r?.firstByte.split(separator:" ").first.flatMap({Double($0)}) { delays=Array((delays+[n]).suffix(20)) }
                verified = r != nil
                reading.ip = r?.ip ?? "—"
                reading.firstByte = r?.firstByte ?? "—"
            }
            if wantsGlobal && verified && !global && !requested {
                requested=true
                stage="准备全局模式"
                if !authorizeBridge() {stop(); status="未授权全局 TUN";return}
            }
            status = verified ? (global ? "全局 TUN 已连接":"代理已连接") : "出口验证失败"
        }
    }

    func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(endpoint, forType: .string)
        copied = true
    }
}

private let ink = Color(red:0.035,green:0.105,blue:0.13)
private let jade = Color(red:0.02,green:0.87,blue:0.65)
private let sun = Color(red:1,green:0.83,blue:0.16)

struct Flight:View {
    var online:Bool
    @Environment(\.accessibilityReduceMotion) var reduce
    var body:some View {
        ZStack {
            Circle().fill(sun).frame(width:100).offset(x:46,y:-18)
            Canvas { g,_ in
                var arc=Path()
                arc.move(to:.init(x:0,y:190))
                arc.addCurve(to:.init(x:156,y:121),control1:.init(x:170,y:190),control2:.init(x:10,y:90))
                g.stroke(arc,with:.color(ink.opacity(0.47)),style:.init(lineWidth:2,lineCap:.round,dash:[3,6]))
                for i in 0...2 {
                    g.stroke(Path(ellipseIn:CGRect(x:130-i*24,y:26-i*24,width:132+i*48,height:132+i*48)),with:.color(.white.opacity(0.38)),lineWidth:1)
                }
            }
            TimelineView(.animation(minimumInterval:1/24,paused:reduce || !online)) { tick in
                Canvas { g,_ in
                    func facet(_ color:Color,_ points:[CGPoint]) {
                        var p=Path()
                        p.addLines(points)
                        p.closeSubpath()
                        g.fill(p,with:.color(color))
                    }
                    let nose=CGPoint(x:264,y:34),fold=CGPoint(x:134,y:109),tail=CGPoint(x:138,y:164),wing=CGPoint(x:156,y:121)
                    facet(Color(red:0.03,green:0.49,blue:0.44),[fold,tail,nose])
                    facet(Color(red:0.02,green:0.33,blue:0.34),[tail,wing,.init(x:190,y:134)])
                    facet(.white,[.init(x:55,y:83),fold,nose])
                    facet(Color(red:0.87,green:1,blue:0.98),[wing,.init(x:221,y:156),nose])
                    facet(.white,[wing,.init(x:208,y:129),nose])
                }.shadow(color:ink.opacity(0.17),radius:10,y:14)
                .offset(y:online && !reduce ? 5*sin(tick.date.timeIntervalSinceReferenceDate*2):0)
            }
        }.frame(width:300,height:210).accessibilityHidden(true)
    }
}

struct Dashboard:View {
    @AppStorage("interfaceLanguage") private var language="system"
    private func tr(_ value:String)->String { localized(value,language) }

    @ObservedObject var tunnel:Tunnel
    @ObservedObject var sync:SyncModel
    @State private var syncOpen=false
    var body:some View {
        VStack(spacing:16) {
            HStack {
                Image(systemName:"paperplane.fill").font(.title3.bold()).frame(width:38,height:38).background(jade,in:Circle())
                Text("AeroVPN").font(.system(size:26,weight:.black)).tracking(-1)
                Spacer()
                Picker("Language",selection:$language) {
                    Text(language=="zh" || (language=="system" && Locale.preferredLanguages.first?.hasPrefix("zh")==true) ? "跟随系统":"System").tag("system")
                    Text("简体中文").tag("zh")
                    Text("English").tag("en")
                }.labelsHidden().frame(width:116)
                Button {syncOpen=true} label:{
                    Label(sync.busy ? tr("同步中") : sync.signed ? (sync.enabled ? tr("自动同步") : tr("已登录")) : tr("Google 登录与同步"),systemImage:"lock.icloud")
                        .font(.headline).padding(.horizontal,16).frame(height:36).background(.white,in:Capsule())
                }.buttonStyle(.plain).help(tr(sync.message))
            }.padding(.bottom,4)
            HStack(spacing:0) {
                VStack(alignment:.leading,spacing:10) {
                    Label(tunnel.smart ? tr("智能选线 · 故障切换"):tr("主备自动切换"),systemImage:"arrow.triangle.branch").font(.headline)
                    Text(tr(tunnel.stage=="就绪，请断开其他 VPN" ? tunnel.stage:tunnel.status)).font(.system(size:36,weight:.heavy)).lineLimit(1).minimumScaleFactor(0.49)
                    Text(tr("出口 IP   ")+tunnel.reading.ip).monospacedDigit().textSelection(.enabled)
                    Button(action:tunnel.toggle) {
                        Label(tunnel.running ? tr("断开连接"):(tunnel.wantsGlobal ? tr("连接全局 TUN"):tr("连接代理")),systemImage:"power")
                            .font(.system(size:15,weight:.bold)).foregroundStyle(.white)
                            .frame(width:180,height:44).background(ink,in:Capsule())
                    }.buttonStyle(.plain).padding(.top,10)
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.leading,28)
                Flight(online:tunnel.verified)
            }.background(LinearGradient(colors:[Color(red:0.52,green:1,blue:0.85),jade],startPoint:.topLeading,endPoint:.bottomTrailing))
            .clipShape(RoundedRectangle(cornerRadius:26))
            HStack(spacing:16) {
                chart(tr("HTTPS 首包"),tunnel.reading.firstByte,tunnel.delays,jade,"waveform.path.ecg",false)
                chart(tr("下载速率"),tunnel.reading.speed,tunnel.rates,sun,"arrow.down",true)
            }
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Text("HTTP / SOCKS5").font(.caption.bold()).foregroundStyle(.secondary)
                    Text(endpoint).font(.headline.monospacedDigit())
                }
                Button(action:tunnel.copy) {Image(systemName:tunnel.copied ? "checkmark":"doc.on.doc")}.buttonStyle(.plain).help(tr("复制地址"))
                Spacer()
                Picker(tr("节点来源"),selection:$tunnel.cached) {
                    Text(tr("本机")).tag(false)
                    Text(tr("离线缓存")).tag(true)
                }.pickerStyle(.segmented).frame(width:235).disabled(tunnel.running)
            }.padding(18).background(.white,in:RoundedRectangle(cornerRadius:18))
            HStack {
                Toggle(tr("智能选线"),isOn:$tunnel.smart).toggleStyle(.switch).disabled(tunnel.running)
                    .help(tr("启动并行探测共约 1 MiB，之后每 5 分钟复测，每 30 分钟重测吞吐。"))
                Spacer()
                Text(tr(tunnel.routeInfo)).font(.caption).monospacedDigit()
                Spacer()
                Picker(tr("模式"),selection:$tunnel.wantsGlobal) {
                    Text(tr("代理")).tag(false)
                    Text(tr("全局 TUN")).tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width:155).disabled(tunnel.running)
            }
            HStack {
                Text(tunnel.stage.isEmpty ? (tunnel.wantsGlobal ? tr("全局模式 · 首次连接需系统确认"):tr("本地代理")) : tr(tunnel.stage))
                Spacer()
                Text(tr(sync.message)).lineLimit(1).help(tr(sync.message))
                Link(destination:URL(string:"https://github.com/simplewei/AeroVPN/blob/main/GOOGLE.md")!) {Image(systemName:"questionmark.circle")}
            }.font(.callout).foregroundStyle(.secondary)
        }.padding(24).frame(width:680).foregroundStyle(ink)
        .background(Color(red:0.946,green:0.959,blue:0.965).ignoresSafeArea())
        .sheet(isPresented:$syncOpen){SyncPanel(sync:sync)}
        .preferredColorScheme(.light)
    }
    func chart(_ title:String,_ value:String,_ samples:[Double],_ color:Color,_ icon:String,_ download:Bool) -> some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Image(systemName:icon).font(.headline).frame(width:30,height:30).background(color.opacity(0.42),in:Circle())
                Text(title).font(.headline)
                Spacer()
                Button(download ? tr("测速 · 5 MB"):tr("检查出口")){tunnel.probe(download:download)}
                    .buttonStyle(.plain).font(.caption.bold()).padding(.horizontal,11).frame(height:26)
                    .background(ink.opacity(0.055),in:Capsule())
                    .disabled(tunnel.busy || !tunnel.running || (download && !tunnel.verified))
            }
            Text(tr(value)).font(.system(size:28,weight:.bold,design:.rounded)).monospacedDigit()
            Canvas { ctx,size in
                let peak = max(1,samples.max() ?? 1)*1.1
                var line = Path()
                for (i,v) in samples.enumerated() {
                    let point = CGPoint(x:3+Double(i)*(size.width-6)/Double(max(1,samples.count-1)),y:size.height*(1-v/peak))
                    if i==0 { line.move(to:point) } else { line.addLine(to:point) }
                    ctx.fill(Path(ellipseIn:CGRect(x:point.x-2,y:point.y-2,width:4,height:4)),with:.color(color))
                }
                ctx.stroke(line,with:.color(color),lineWidth:1.5)
            }.frame(height:24).overlay(alignment:.leading) {
                if samples.isEmpty {Text(tr("等待采样")).font(.caption).foregroundStyle(.secondary)}
            }
        }.padding(18).background(.white,in:RoundedRectangle(cornerRadius:20))
    }
}

@main
@MainActor
struct AeroVPN: App {
    @AppStorage("interfaceLanguage") private var language="system"
    private func tr(_ value:String)->String { localized(value,language) }

    @StateObject var sync = SyncModel()
    @StateObject var tunnel = Tunnel()
    @Environment(\.openWindow) var openWindow
    var body: some Scene {
        Window("AeroVPN", id: "dashboard") {
            Dashboard(tunnel:tunnel,sync:sync)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in tunnel.stop() }
        }.windowStyle(.hiddenTitleBar).windowResizability(.contentSize)
        MenuBarExtra("AeroVPN", systemImage: tunnel.verified ? "paperplane.fill" : "paperplane") {
            Text(tr(tunnel.status))
            Button(tr("显示 AeroVPN")) {
                openWindow(id: "dashboard")
                NSApp.activate(ignoringOtherApps: true)
            }
            Button(tunnel.running ? tr("断开") : tr("连接")) { tunnel.toggle() }
            Button(tr("测速 · 5 MB")) { tunnel.probe(download: true) }.disabled(!tunnel.verified || tunnel.busy)
            Divider()
            Button(tr("退出")) { tunnel.stop(); NSApp.terminate(nil) }
        }
    }
}
