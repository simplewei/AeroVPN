import SwiftUI
import AppKit

let endpoint = "127.0.0.1:18789"

struct Reading {
    var ip = "—"
    var firstByte = "—"
    var speed = "—"
}

func measure(download: Bool) -> Reading? {
    let curl = Process()
    let pipe = Pipe()
    curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
    curl.arguments = ["-q", "--noproxy", "", "-fsS", "--max-time", "25",
                      "--proxy", "http://" + endpoint] + (download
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
        p.arguments = [path, cached ? "cached" : "serve", "en0"]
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
        status = "正在启动"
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
            busy = false
            var count = 0
            while engine === p {
                if !p.isRunning { stop(); status = "引擎已退出"; return }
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
            let r = await Task.detached { measure(download: download) }.value
            guard engine === p, p.isRunning else { return }
            busy = false
            if download {
                if let n=r?.speed.split(separator:" ").first.flatMap({Double($0)}) { rates=Array((rates+[n]).suffix(20)) }
                reading.speed = r?.speed ?? "失败"
            } else {
                if let n=r?.firstByte.split(separator:" ").first.flatMap({Double($0)}) { delays=Array((delays+[n]).suffix(20)) }
                verified = r != nil
                reading.ip = r?.ip ?? "—"
                reading.firstByte = r?.firstByte ?? "—"
            }
            status = verified ? "代理已连接" : "出口验证失败"
        }
    }

    func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(endpoint, forType: .string)
        copied = true
    }
}

struct Orbit: View {
    let online: Bool
    @Environment(\.accessibilityReduceMotion) var reduced
    // Simplified continent outlines in longitude and latitude for the decorative globe.
    static let dots: [(Double, Double)] = {
        let regions: [[(Int,Int)]] = [
            [(-168,66),(-148,71),(-124,69),(-94,74),(-60,52),(-81,26),(-98,18),(-83,9),(-104,17),(-126,46),(-135,59)],
            [(-82,9),(-62,10),(-35,-6),(-42,-23),(-55,-36),(-68,-55),(-76,-19)],
            [(-73,78),(-28,84),(-20,71),(-45,59)],
            [(-17,16),(-9,36),(13,37),(32,31),(44,12),(51,10),(33,-29),(18,-35),(9,-6),(4,5),(-14,5)],
            [(-10,36),(-7,51),(10,56),(19,70),(44,66),(75,73),(114,74),(165,68),(179,63),(141,49),(130,37),(108,19),(105,4),(88,23),(78,8),(68,24),(49,29),(40,42),(28,40),(20,47),(10,43)],
            [(34,31),(57,23),(44,12)],[(112,-23),(132,-11),(145,-14),(154,-30),(142,-39),(129,-32),(114,-35)],
            [(97,5),(121,-5),(140,-5),(121,-10),(105,-7)],[(129,32),(144,45),(140,35)],[(47,-14),(50,-17),(44,-26)]
        ]
        var land = Path()
        for shape in regions {
            land.addLines(shape.map { CGPoint(x: $0.0, y: $0.1) })
            land.closeSubpath()
        }
        var result: [(Double,Double)] = []
        for y in stride(from: -60.0, through: 84, by: 2.5) {
            for x in stride(from: -180.0, to: 180, by: 2.5) {
                if land.contains(CGPoint(x:x,y:y),eoFill:true) { result.append((x * .pi/180,y * .pi/180)) }
            }
        }
        return result
    }()
    var body: some View {
        TimelineView(.animation(minimumInterval: 1/18, paused: reduced || !online)) { frame in
            Canvas { ctx, size in
                let t = online && !reduced ? frame.date.timeIntervalSinceReferenceDate : 0
                let mint = Color(red:0.31,green:0.98,blue:0.85)
                let c = CGPoint(x:size.width/2,y:size.height/2)
                let radius = min(c.x,c.y)*0.76
                func circle(_ r: Double) -> Path {
                    Path(ellipseIn:CGRect(x:c.x-r,y:c.y-r,width:2*r,height:2*r))
                }
                ctx.fill(circle(radius),with:.radialGradient(Gradient(colors:[.cyan.opacity(0.28),.blue.opacity(0.04),.cyan.opacity(0.18)]),center:c,startRadius:0,endRadius:radius))
                for i in 0...2 {
                    ctx.stroke(circle(radius+Double(i)*13),with:.color(.cyan.opacity(i==0 ? 0.44:0.19)),style:StrokeStyle(lineWidth:i==2 ? 3:0.7,dash:i==2 ? [1,7]:[]))
                }
                for k in 1...5 {
                    let s = Double(k)/6
                    for y in [-1.0,1.0] {
                        let w = radius*sqrt(1-s*s)
                        var line=Path()
                        line.move(to:CGPoint(x:c.x-w,y:c.y+y*radius*s))
                        line.addLine(to:CGPoint(x:c.x+w,y:c.y+y*radius*s))
                        ctx.stroke(line,with:.color(.cyan.opacity(0.12)),lineWidth:0.6)
                    }
                    let w = radius*s
                    ctx.stroke(Path(ellipseIn:CGRect(x:c.x-w,y:c.y-radius,width:2*w,height:2*radius)),with:.color(.cyan.opacity(0.12)),lineWidth:0.6)
                }
                var points=Path()
                for (lon,lat) in Self.dots {
                    let a = lon - 1.48 - t*0.045
                    guard cos(a)>0 else {continue}
                    let x = c.x + radius*cos(lat)*sin(a)
                    let y = c.y - radius*sin(lat)
                    points.addEllipse(in:CGRect(x:x-1.1,y:y-1.1,width:2.2,height:2.2))
                }
                ctx.fill(points,with:.linearGradient(Gradient(colors:[mint,.cyan,.blue]),startPoint:.zero,endPoint:CGPoint(x:size.width,y:size.height)))
                for i in 0...1 {
                    var ring = ctx
                    ring.translateBy(x:c.x,y:c.y)
                    ring.rotate(by:.degrees(i==0 ? -24:29))
                    let w = radius * 1.42, h = radius * 0.36
                    ring.stroke(Path(ellipseIn:CGRect(x:-w,y:-h,width:2*w,height:2*h)),with:.color(mint.opacity(0.36)),lineWidth:0.9)
                    let a = t*0.75 + Double(i)*3.7
                    ring.addFilter(.shadow(color:mint,radius:5))
                    ring.fill(Path(ellipseIn:CGRect(x:w*cos(a)-3,y:h*sin(a)-3,width:6,height:6)),with:.color(mint))
                }
            }
        }.accessibilityHidden(true)
    }
}

struct Dashboard: View {
    @ObservedObject var tunnel: Tunnel
    @State private var syncOpen=false
    @State private var identity = "验证 Google 身份"
    var accent: Color { tunnel.verified ? .mint : .cyan }
    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Image(systemName:"paperplane.fill").font(.title).foregroundStyle(.cyan)
                Text("AeroVPN").font(.system(size:24,weight:.bold,design:.rounded))
                Spacer()
                Label("主备自动切换",systemImage:"arrow.triangle.branch").foregroundStyle(.secondary)
                Divider().frame(height:16)
                Circle().fill(tunnel.verified ? .mint : tunnel.running ? .orange : .gray).frame(width:8,height:8)
                Text(tunnel.status).fontWeight(.medium)
            }
            HStack(spacing: 12) {
                ZStack {
                    RadialGradient(colors:[accent.opacity(0.18),.clear],center:.center,startRadius:0,endRadius:175)
                    Orbit(online:tunnel.verified)
                    Button(action:tunnel.toggle) {
                        Image(systemName:"power").font(.system(size:32,weight:.medium))
                            .foregroundStyle(accent).frame(width:78,height:78)
                            .background(Color(red:0.03,green:0.07,blue:0.13),in:Circle())
                            .overlay(Circle().stroke(accent,lineWidth:1.6))
                            .shadow(color:accent.opacity(0.6),radius:16)
                    }.buttonStyle(.plain).accessibilityLabel(tunnel.running ? "断开" : "连接")
                }.frame(width:340,height:300)
                VStack(spacing:12) {
                    chart("HTTPS 首包",tunnel.reading.firstByte,tunnel.delays,.cyan,"waveform.path.ecg")
                    chart("下载速率",tunnel.reading.speed,tunnel.rates,.mint,"arrow.down.to.line")
                    HStack {
                        Button("检查出口") { tunnel.probe() }
                        Button("测速 · 5 MB") { tunnel.probe(download:true) }.disabled(!tunnel.verified)
                    }.controlSize(.large).disabled(tunnel.busy || !tunnel.running)
                }.frame(width:245)
            }
            HStack {
                Label("出口 IP",systemImage:"globe.asia.australia").foregroundStyle(.secondary)
                Text(tunnel.reading.ip).textSelection(.enabled)
                Spacer()
                Text("HTTP / SOCKS5").foregroundStyle(.secondary)
                Text(endpoint)
                Button(action:tunnel.copy) {Image(systemName:tunnel.copied ? "checkmark":"doc.on.doc")}
                    .buttonStyle(.plain).foregroundStyle(accent)
            }.monospacedDigit().padding(16).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:14))
            HStack {
                Picker("节点凭据",selection:$tunnel.cached) {
                    Text("本机").tag(false)
                    Text("离线缓存").tag(true)
                }.frame(width:214).disabled(tunnel.running)
                Button("加密同步"){syncOpen=true}.disabled(tunnel.running)
                    .sheet(isPresented:$syncOpen){SyncPanel()}
                Spacer()
                Button(identity) { verify() }.disabled(identity=="等待授权…")
                Link(destination:URL(string:"https://github.com/simplewei/AeroVPN/blob/main/GOOGLE.md")!) {
                    Image(systemName:"questionmark.circle")
                }
            }
            Text(tunnel.cached ? "离线缓存由钥匙串解锁 · 仅代理手动配置的应用" : "点击电源启动本地代理  ·  仅代理手动配置的应用  ·  身份验证不读取云端密钥")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(28).frame(width:668)
        .background(LinearGradient(colors:[Color(red:0.04,green:0.12,blue:0.19),Color(red:0.025,green:0.04,blue:0.09)],startPoint:.topLeading,endPoint:.bottomTrailing).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
    func chart(_ title:String,_ value:String,_ samples:[Double],_ color:Color,_ icon:String) -> some View {
        VStack(alignment:.leading,spacing:9) {
            Label(title,systemImage:icon).foregroundStyle(color)
            Text(value).font(.system(size:25,weight:.semibold,design:.rounded)).monospacedDigit()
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
                if samples.isEmpty {Text("等待采样").font(.caption).foregroundStyle(.secondary)}
            }
        }.padding(14).background(.white.opacity(0.05),in:RoundedRectangle(cornerRadius:16))
        .overlay(RoundedRectangle(cornerRadius:16).stroke(color.opacity(0.17)))
    }
    func verify() {
        guard let path=Bundle.main.path(forResource:"engine",ofType:"pl") else {return}
        identity="等待授权…"
        Task {
            let ok = await Task.detached {
                let p=Process(), control=Pipe()
                p.executableURL=URL(fileURLWithPath:"/usr/bin/perl")
                p.arguments=[path,"identity"]
                p.standardInput=control
                p.standardOutput=FileHandle.nullDevice
                p.standardError=FileHandle.nullDevice
                do {try p.run()} catch {return false}
                p.waitUntilExit()
                return p.terminationStatus==0
            }.value
            identity=ok ? "Google 验证成功 ✓" : "重试 Google 验证"
        }
    }
}

@main
struct AeroVPN: App {
    @StateObject var tunnel = Tunnel()
    @Environment(\.openWindow) var openWindow
    var body: some Scene {
        Window("AeroVPN", id: "dashboard") {
            Dashboard(tunnel: tunnel)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in tunnel.stop() }
        }.windowStyle(.hiddenTitleBar).windowResizability(.contentSize)
        MenuBarExtra("AeroVPN", systemImage: tunnel.verified ? "paperplane.fill" : "paperplane") {
            Text(tunnel.status)
            Button("显示 AeroVPN") {
                openWindow(id: "dashboard")
                NSApp.activate(ignoringOtherApps: true)
            }
            Button(tunnel.running ? "断开" : "连接") { tunnel.toggle() }
            Button("测速 · 5 MB") { tunnel.probe(download: true) }.disabled(!tunnel.verified || tunnel.busy)
            Divider()
            Button("退出") { tunnel.stop(); NSApp.terminate(nil) }
        }
    }
}
