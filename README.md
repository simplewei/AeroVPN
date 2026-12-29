# AeroVPN

[简体中文](README.zh-CN.md) · [Google Drive setup](GOOGLE.md) · [MIT](LICENSE)

AeroVPN is a SwiftUI menu bar app for macOS 13 and later. The 0.6.1 preview provides a local HTTP/SOCKS5 proxy, adaptive failover, experimental system-wide TUN routing, and optional encrypted Google Drive sync. Select **System**, **简体中文**, or **English** in the main window. The selection persists across launches.

## Build and connect

1. Install Apple's Command Line Tools and Hiddify in `/Applications`. This preview targets Hiddify 5.9.15, Wi-Fi on `en0`, and one local Hiddify JSON profile containing a two-member fallback group with VLESS over WebSocket and verified TLS on port 443. The core is supplied by your Hiddify installation.
2. Run `bash build.sh` and open `build/AeroVPN.app`. The local build is ad hoc signed and has not been notarized.
3. Choose **Local** or an encrypted **Cache** restored from Drive. For **Proxy**, click **Connect proxy** and set your application's HTTP or SOCKS5 proxy to `127.0.0.1:18789`. Remove that setting when you disconnect.
4. For **Global TUN**, select the mode and click **Connect TUN**. Review the macOS administrator prompt on first use in each app session. If another VPN owns the routes, wait for the ready message before disconnecting it. AeroVPN waits up to three minutes. Remain at the Mac during handoff in case you need to restore your previous VPN.

## What runs on your Mac

- The GUI starts an unprivileged proxy. A separate temporary administrator process supervises TUN for the lifetime of that GUI session. It uses the root-owned Hiddify system component and a fixed loopback SOCKS5 target. The TUN configuration contains no node credentials. The app does not store your administrator password or install a login service. **Disconnect** closes the proxy and tunnel. **Quit** ends the supervisor. The build embeds the bridge template from `TUN.command`. No Terminal window is required.
- Global mode uses route-based TUN with IPv4 and IPv6 addresses. It does not implement a kill switch. Traffic can go directly during handoff or after shutdown. More specific routes, interface-bound apps and some system DNS can bypass the tunnel. Only port 53 requests reaching TUN are redirected to encrypted DNS. Hiddify policy rules are not imported.
- Local listeners have no proxy authentication. Use a trusted single-user Mac. The controller uses a per-run random token. Temporary proxy files are private and removed after startup. An abrupt crash can leave files behind.
- The alternative `perl AeroVPN.command` web interface supports fixed failover and local proxy mode only. Its local control API checks Host, Origin and a session token. Use one frontend at a time.

## Smart routing and measurements

The app compares two 512 KiB Cloudflare downloads in parallel at startup and every 30 minutes. It estimates a 2 MiB transfer as time to first byte plus four times body transfer time. In between, a 4 KiB check runs per route every five minutes. New connections switch when the estimated cost drops by more than 15% or the preferred route fails. Both priorities retain failover. A preferred route is not a guarantee that every stream uses it.

Cloudflare exit checks run about once a minute while connected. HTTPS TTFB includes setup and server response time. A manual download uses 5 MB. Cloudflare can see the exit IP. For optional backups, see [Drive setup](GOOGLE.md) and the [privacy policy](https://simplewei.github.io/AeroVPN/privacy.html).

## Tests

```sh
perl routes.t
perl google.t
mkdir -p build
swiftc -target "$(uname -m)-apple-macosx13.0" -parse-as-library Drive.swift Sync.swift VaultTests.swift -o build/tests
build/tests
```

With AeroVPN disconnected, `perl engine.pl test` checks a real proxy and downloads 5 MB. `perl engine.pl test-backup` uses an unreachable loopback address in a temporary copy to exercise failover. Never commit private profiles, OAuth files, recovery keys, or raw diagnostic logs.
