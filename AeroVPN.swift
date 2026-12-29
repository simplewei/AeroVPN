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
    @Published var google = false
    @Published var version = "latest"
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
        p.arguments = [path, google ? "google" : "serve", "en0", version]
        p.standardInput = control
        p.standardOutput = output
        p.standardError = output
        p.environment = ["HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        do { try p.run() } catch { status = "无法启动引擎"; return }
        input = control
        engine = p
        running = true
        busy = true
        status = google ? "等待 Google 授权" : "正在启动"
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
                reading.speed = r?.speed ?? "失败"
            } else {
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

struct Dashboard: View {
    @ObservedObject var tunnel: Tunnel
    var accent: Color { tunnel.verified ? .mint : .cyan }
    var body: some View {
        VStack(spacing: 22) {
            HStack {
                Image(systemName: "paperplane.fill").foregroundStyle(accent)
                Text("AeroVPN").font(.title2.bold())
                Spacer()
                Label("主备自动切换", systemImage: "arrow.triangle.branch")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Picker("凭据来源", selection: $tunnel.google) {
                    Text("本机").tag(false)
                    Text("Google 登录").tag(true)
                }.pickerStyle(.segmented)
                if tunnel.google {
                    TextField("版本", text: $tunnel.version).frame(width: 66)
                }
            }.disabled(tunnel.running)
            if tunnel.google {
                Link("配置 Secret Manager 与桌面 OAuth ↗", destination: URL(string: "https://github.com/simplewei/AeroVPN/blob/main/GOOGLE.md")!)
            }
            Button(action: tunnel.toggle) {
                ZStack {
                    ForEach(0..<3) { i in
                        Circle().stroke(accent.opacity(0.32 - Double(i) * 0.12), lineWidth: 1)
                            .padding(CGFloat(i) * -12)
                    }
                    Circle().fill(LinearGradient(colors: [accent, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .padding(7).shadow(color: accent.opacity(0.35), radius: 24)
                    Image(systemName: "power").font(.system(size: 40, weight: .medium))
                }.frame(width: 112, height: 112).contentShape(Circle())
            }.buttonStyle(.plain).padding(.top, 32).padding(.bottom, 10)
             .accessibilityLabel(tunnel.running ? "断开" : "连接")
            VStack(spacing: 7) {
                Text(tunnel.status).font(.title.bold())
                Text(tunnel.running ? "出口  \(tunnel.reading.ip)" : "点击电源按钮启动本地代理")
                    .foregroundStyle(.secondary).monospacedDigit().textSelection(.enabled)
            }
            HStack {
                metric("HTTPS 首包", tunnel.reading.firstByte)
                Divider().frame(height: 36)
                metric("下载速率", tunnel.reading.speed)
            }.padding(16).background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 16))
            HStack {
                Label("HTTP / SOCKS5", systemImage: "network")
                Spacer()
                Text(endpoint).monospacedDigit()
                Button(action: tunnel.copy) {
                    Image(systemName: tunnel.copied ? "checkmark" : "doc.on.doc")
                }.help("复制代理地址")
            }
            HStack {
                Button("检查出口") { tunnel.probe() }
                Button("测速 · 5 MB") { tunnel.probe(download: true) }.disabled(!tunnel.verified)
            }.disabled(!tunnel.running || tunnel.busy).controlSize(.large)
            Text("仅使用此代理的应用通过隧道连接 · 不更改系统网络")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(30).frame(width: 420)
        .background(RadialGradient(colors: [Color(red: 0.07, green: 0.2, blue: 0.32), Color(red: 0.04, green: 0.065, blue: 0.115)], center: .top, startRadius: 0, endRadius: 480).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
    func metric(_ title: String, _ value: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
        }.frame(maxWidth: .infinity)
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
