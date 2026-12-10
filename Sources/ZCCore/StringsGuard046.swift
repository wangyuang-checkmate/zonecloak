import Foundation

// The texts of 0.4.6's helper-side fixes (workstream A): the rows of "Block traffic outside the
// tunnel" and "Wi‑Fi off while protected" in Privacy Fixes, their costs, what each waits for, and
// the browsers' WebRTC policy's title and cost (its behaviour is workstream B's). Each says the
// conclusion, never what it was drawn from: no address, no interface or service name, no network.

extension Strings {
    /// `nil` for a key this table does not have (`Strings.template` then asks the others).
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func guard046(_ key: StringKey) -> (zh: String, en: String)? {
        switch key {
        // Titles.
        case .fxTunnelGuard: return ("隧道外断网", "Block traffic outside the tunnel")
        case .fxWiFiOff: return ("保护开启时关闭无线局域网", "Turn off Wi‑Fi while protected")
        case .fxBrowserWebRTC: return ("限制浏览器的 WebRTC", "Restrict WebRTC in browsers")

        // Off, with Turn On…: what it does and what it costs.
        case .fnTunnelGuardOff:
            return ("开启后，隧道开着时，物理网卡上除了发往 VPN 服务器、DHCP 和 IPv6 邻居发现的包都会被丢弃：局域网打印、投屏、AirDrop 以外的本地服务、走物理网卡的 DNS 都会不通；隧道一断就自动撤销。连需要网页登录的网络时，用“暂时放行 5 分钟”。开启需要管理员密码。",
                    "When on and while the tunnel is up, everything your Mac sends on its network interfaces is dropped except what goes to the VPN server, DHCP and IPv6 neighbor discovery: printing on your network, casting, local services other than AirDrop and DNS outside the tunnel stop working. It's lifted as soon as the tunnel goes down. For a network that needs you to sign in on a web page, use Allow for 5 Minutes. Turning it on requires an administrator password.")
        case .fnWiFiOffOff:
            return ("开启后，保护开启期间无线局域网会被关闭，附近无线局域网信号里的国家码就不会被这台 Mac 读到；关闭保护或这一项时恢复原来的状态。只在有线网络连着时才能开启。开启需要管理员密码。",
                    "When on, Wi‑Fi is off while protection is on, so your Mac doesn't pick up the country code in nearby Wi‑Fi signals. Turning protection or this fix off puts Wi‑Fi back as it was. It can only be turned on while a wired network is connected. Turning it on requires an administrator password.")
        case .fnBrowserWebRTCOff:
            return ("开启后，浏览器会显示“由你的单位管理”；严格模式下部分视频通话会改走 TCP 或连不上。开启需要管理员密码。",
                    "When on, your browser says it's managed by your organization, and in strict mode some video calls fall back to TCP or don't connect. Turning it on requires an administrator password.")

        // Done.
        case .fdTunnelGuard:
            return ("隧道开着时，物理网卡只能发往 VPN 服务器、DHCP 和 IPv6 邻居发现，其他包都会被丢弃。隧道一断就自动撤销。",
                    "While the tunnel is up, your network interfaces only send to the VPN server, DHCP and IPv6 neighbor discovery. Everything else is dropped. It's lifted as soon as the tunnel goes down.")
        case .fdWiFiOff:
            return ("保护开启期间，无线局域网已关闭。关闭保护或这一项时，会恢复原来的状态。",
                    "Wi‑Fi is off while protection is on. Turning protection or this fix off puts it back as it was.")
        case .fdBrowserWebRTC:
            return ("浏览器的 WebRTC 已被限制，网页无法借此绕过 VPN 得知你的地址。",
                    "WebRTC is restricted in your browsers, so web pages can't use it to learn your address around the VPN.")

        // Could not be done here.
        case .fhTunnelGuard:
            return ("助手无法在这台 Mac 上加入隧道外断网的规则，或规则没有在确认时间内让流量走隧道，已撤销。",
                    "The helper couldn't add the rule that blocks traffic outside the tunnel on this Mac, or traffic didn't go through the tunnel in time with it, so it was lifted.")
        case .fhWiFiOff:
            return ("助手无法关闭无线局域网。可以在控制中心手动关闭。", "The helper can't turn off Wi‑Fi. You can turn it off in Control Center.")
        case .fhBrowserWebRTC:
            return ("助手无法为浏览器写入 WebRTC 策略。", "The helper can't write the WebRTC policy for your browsers.")

        // Waiting: the tunnel guard.
        case .fpTunnelGuard: return ("等待 VPN 隧道接管默认路由。", "Waiting for the VPN tunnel to carry your traffic.")
        case .fwTunnelNoNode:
            return ("等待找到 VPN 服务器的地址。找到之前不会断网，否则隧道本身也会断。",
                    "Waiting to find the VPN server's address. Nothing is blocked until then, or the tunnel itself would stop.")
        case .fwTunnelDNSOnPhysical:
            return ("需要先让系统 DNS 走隧道（打开“系统 DNS 跟随 VPN”或客户端的 DNS 劫持），否则断网后无法解析域名。",
                    "System DNS needs to go through the tunnel first (turn on System DNS follows the VPN, or your client's DNS hijacking), or names couldn't be looked up once blocked.")
        case .fwTunnelMainRules:
            return ("另一个工具替换了 pf 的主规则，隧道外断网的规则不会被执行。",
                    "Another tool replaced pf's main rules, so the rule that blocks traffic outside the tunnel isn't applied.")
        case .fwTunnelMullvad:
            return ("Mullvad 的锁定模式已经在做同样的事。", "Mullvad's lockdown mode already does the same.")
        case .fwTunnelPaused:
            return ("已暂时放行，可以在网页上登录网络。时间到了会自动恢复。",
                    "Allowed for now, so you can sign in to the network on a web page. It's blocked again when the time is up.")
        case .fwTunnelConfirming:
            return ("规则已加入，正在确认流量仍然走隧道。", "The rule is in place. Checking that traffic still goes through the tunnel.")
        case .fwTunnelProtectionOff:
            return ("保护关着：隧道外断网已撤销，保护开启后才会生效。",
                    "Protection is off: traffic outside the tunnel isn't blocked until protection is on again.")
        case .btnPauseTunnelGuard: return ("暂时放行 5 分钟", "Allow for 5 Minutes")
        case .btnResumeTunnelGuard: return ("结束放行", "Block Again")

        // Waiting: Wi‑Fi.
        case .fpWiFiOff: return ("等待保护开启。", "Waiting for protection to be on.")
        case .fwWiFiNoWired:
            return ("需要有线网络：没有有线网络时关闭无线局域网会让这台 Mac 断网。",
                    "Needs a wired network: turning off Wi‑Fi without one would cut your Mac off.")
        case .fwWiFiWiredLost:
            return ("有线网络断了：无线局域网仍关着；要用无线局域网请先关掉这一项。",
                    "Your wired network is gone: Wi‑Fi stays off. To use Wi‑Fi, turn this fix off first.")
        case .fwWiFiNone: return ("这台 Mac 没有无线局域网接口。", "Your Mac has no Wi‑Fi interface.")

        default: return nil
        }
    }
}
