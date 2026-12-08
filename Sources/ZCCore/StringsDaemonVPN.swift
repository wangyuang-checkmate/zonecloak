import Foundation

// The texts of a VPN with its own daemon (0.4.0). One more table of `Strings`, in a file of its own: the keys are
// in `StringKey`, and the test that keeps both languages in step covers them like every other.
//
// {client} is the client's name from the catalogue ("Mullvad VPN"), {apps} a list of app names.
// The words in quotation marks are the client's own labels for its settings, so that they can be
// found there.

extension Strings {
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func daemonVPN(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        // What to do
        case .dvConnectTitle: return ("连接 {client}", "Connect {client}")
        case .dvConnectText:
            return ("{client} 没有连接，或者这台 Mac 的流量没有走它的隧道。请点“连接”；如果它已经显示为已连接，请在 {client} 里断开后再连接一次。",
                    "{client} is not connected, or this Mac's traffic does not go through its tunnel. Press Connect; if it already shows as connected, disconnect and connect again in {client}.")
        case .dvBtnConnect: return ("连接", "Connect")
        case .dvExcludedTitle: return ("把 {apps} 从 {client} 的分流里移出", "Take {apps} out of split tunnelling in {client}")
        case .dvExcludedText:
            return ("{apps} 在 {client} 的分流里被排除了，它的流量不经过 VPN。请在 {client} 的“分流”设置里把它移出排除名单；在那之前，受保护的应用保持冻结。",
                    "{apps} is excluded by split tunnelling in {client}: its traffic does not go through the VPN. Remove it from the excluded apps in {client}'s split tunnelling settings; until then the protected apps stay frozen.")
        case .dvDNSTitle: return ("让 {client} 自己处理 DNS", "Let {client} handle DNS")
        case .dvDNSText:
            return ("DNS 查询没有确定经过 VPN。请在 {client} 的设置里关掉“使用自定义 DNS 服务器”，并退出这台 Mac 上其他接管 DNS 的程序（广告过滤、本地 DNS 工具等）。不用在系统设置里手动填 DNS：{client} 会把它改回去。",
                    "DNS queries are not known to go through the VPN. In {client}'s settings, turn off “Use custom DNS server”, and quit other programs on this Mac that take over DNS (ad blockers, local DNS tools). There is no need to enter a DNS server in System Settings: {client} sets it back.")
        case .dvIPv6Title: return ("在 {client} 里打开 IPv6", "Turn on IPv6 in {client}")
        case .dvIPv6Text:
            return ("IPv6 流量没有经过 VPN，ZoneCloak 也没能在这个网络上关掉 IPv6。请在 {client} 的 VPN 设置里打开“启用 IPv6”，让 IPv6 也走隧道。",
                    "IPv6 traffic does not go through the VPN, and ZoneCloak could not turn IPv6 off on this network. Turn on “Enable IPv6” in {client}'s VPN settings, so that IPv6 goes through the tunnel as well.")
        case .dvNodeTitle: return ("在 {client} 里选定一个服务器", "Choose one server in {client}")
        case .dvNodeText:
            return ("出口一直在变：在不同地区之间来回变化，或者每次检测时地址都不一样。请在 {client} 里选定一个具体的城市或服务器，不要只选国家。",
                    "The exit keeps changing: between regions, or its address at every check. In {client}, choose one city or one server rather than a whole country.")
        case .dvAnotherTitle: return ("在 {client} 里换一个服务器", "Choose another server in {client}")
        case .dvAnotherText:
            return ("这个出口没能定位：几个定位服务对它在哪个时区说法不一（一小时内不再为它查询，除非你点“立即检查”），或者经这个服务器联系不上它们。请在 {client} 里换一个服务器；“立即检查”会再问一次。手动设定时区不能让受保护的应用继续：它们只在测得的出口核实后运行。",
                    "This exit could not be located: the location services did not agree on its zone (it is not looked up again for an hour unless you press Check Now), or could not be reached through this server. Choose another server in {client}; Check Now asks them again. Setting the zone by hand does not let the protected apps run: they run only once a measured exit is verified.")
        case .dvNotTakenTitle: return ("重新连接 {client}，或换一个其他地区的服务器", "Reconnect {client}, or choose a server in another region")
        case .dvNotTakenText:
            return ("系统助手两次都没有接受测得的出口。最常见的原因：出口在这台 Mac 原来的时区里，而 {client} 自己报告的出口地址还没有和测到的地址对上。请在 {client} 里重新连接，再点“立即检查”；或者换一个其他地区的服务器。",
                    "The system helper did not take the measured exit, twice. The usual reason: the exit is in this Mac's own time zone, and the exit address {client} reports itself has not matched the measured one yet. Reconnect in {client} and press Check Now, or choose a server in another region.")

        // The error state (it blocks all traffic) and a state on its way that does not arrive
        case .dvOpenTitle: return ("打开 {client}", "Open {client}")
        case .dvBlockingTitle: return ("{client} 正在拦截网络：请打开它查看", "{client} is blocking the network: open it")
        case .dvBlockingText:
            return ("{client} 出错了，正在拦截这台 Mac 的全部网络流量。最常见的原因：还没有登录 {client} 的账户，或者找不到符合设置的服务器。请打开 {client}，按它的提示登录或换一个服务器位置，然后连接。在那之前，受保护的应用保持冻结。",
                    "{client} ran into an error and is blocking all of this Mac's network traffic. The usual reasons: you are not logged in to a {client} account, or no server matches its settings. Open {client}, log in or choose another location as it asks, then connect. Until then the protected apps stay frozen.")
        case .dvStuckTitle: return ("打开 {client} 看看", "Open {client} and have a look")
        case .dvStuckText:
            return ("{client} 停在“正在连接”或“正在断开”已经超过半分钟。请打开 {client} 看它的提示；如果它一直停在那里，先断开，再连接一次。",
                    "{client} has been connecting or disconnecting for more than half a minute. Open {client} and see what it says; if it stays there, disconnect and connect again.")

        // Why the apps are frozen, in this client's words
        case .dvRBlocking:
            return ("{client} 出错了，正在拦截全部网络流量（例如没有登录账户，或找不到服务器）。",
                    "{client} ran into an error and is blocking all network traffic (for example: not logged in, or no server found).")
        case .dvRStuck:
            return ("{client} 停在连接或断开的中途，已经超过半分钟。", "{client} has been stuck connecting or disconnecting for more than half a minute.")
        case .dvRNotConnected: return ("{client} 没有连接。", "{client} is not connected.")
        case .dvRChanging: return ("{client} 正在连接或断开，请稍等。", "{client} is connecting or disconnecting: one moment.")
        case .dvRExcluded:
            return ("有受保护的应用在 {client} 的分流里被排除了，它的流量不经过 VPN。",
                    "A protected app is excluded by split tunnelling in {client}: its traffic does not go through the VPN.")

        // The client's section of the Overview
        case .dvStateLabel: return ("状态", "State")
        case .dvStCarrying: return ("已连接，这台 Mac 的流量走它的隧道", "Connected, and its tunnel carries this Mac's traffic")
        case .dvStOtherRoute: return ("已连接，但这台 Mac 的流量走的不是它的隧道", "Connected, but this Mac's traffic does not leave by its tunnel")
        case .dvStNoInterface: return ("已连接（没有读到隧道网卡）", "Connected (the tunnel's interface was not read)")
        case .dvStConnecting: return ("正在连接", "Connecting")
        case .dvStDisconnecting: return ("正在断开", "Disconnecting")
        case .dvStDisconnected: return ("未连接", "Not connected")
        case .dvStError: return ("出错：隧道没能建立，正在拦截网络流量", "Error: no tunnel, and it is blocking network traffic")
        case .dvStUnreadable: return ("读不到状态", "The state could not be read")
        case .dvDNSLabel: return ("DNS", "DNS")
        case .dvDNSForwarded: return ("由 {client} 转发进隧道", "Forwarded into the tunnel by {client}")
        case .dvDNSNotConfirmed: return ("尚未确认经过 VPN", "Not confirmed to go through the VPN")
        case .dvSplitLabel: return ("分流", "Split tunnelling")
        case .dvSplitNone: return ("没有受保护的应用被排除", "No protected app is excluded")
        case .dvSplitExcluded: return ("{apps} 被排除，不经过 VPN", "{apps} excluded: not through the VPN")
        case .dvSplitUnverified: return ("未验证：读不到排除名单", "Not verified: the excluded apps could not be read")
        case .dvLockdownLabel: return ("锁定模式", "Lockdown mode")
        case .dvLockdownOn: return ("已打开", "On")
        case .dvLockdownOff: return ("未打开", "Off")
        case .dvLockdownUnknown: return ("未知", "Not known")
        case .dvLockdownSuggestion:
            return ("建议打开 {client} 的“锁定模式”（Lockdown mode）：VPN 断开时，它会拦住这台 Mac 的全部流量，相当于断网保护。这只是建议，受保护的应用不依赖它。",
                    "Consider turning on Lockdown mode in {client}: while the VPN is disconnected it blocks all of this Mac's traffic, as a kill switch does. This is a suggestion only; the protected apps do not depend on it.")
        case .dvEvDaemonExit: return ("VPN 自己报告的出口地址与测到的一致", "The VPN's own reported exit address is the one measured")

        // The Apps page
        case .dvAppExcluded: return ("在 {client} 的分流里被排除：流量不经过 VPN", "Excluded by split tunnelling in {client}: not through the VPN")
        case .dvAppsUnverified:
            return ("未验证：读不到 {client} 的分流排除名单，无法确认这些应用的流量都经过 VPN。",
                    "Not verified: the apps {client} excludes by split tunnelling could not be read, so it is not known that all of these apps go through the VPN.")

        // After the Connect button
        case .dvMsgConnectAsked: return ("已请 VPN 连接。", "Asked the VPN to connect.")
        case .dvMsgConnectFailed: return ("没能让 VPN 连接，请打开它手动连接。", "The VPN could not be asked to connect. Open it and connect there.")

        // The block of the self-test and of the report
        case .dvDiagTitle: return ("自带守护进程的 VPN：{client}", "VPN with its own daemon: {client}")
        case .dvDiagDaemon: return ("守护进程在运行：{value}", "Daemon running: {value}")
        case .dvDiagStatus: return ("状态可读：{value}", "Status readable: {value}")
        case .dvDiagState: return ("状态：{value}", "State: {value}")
        case .dvDiagRoute: return ("隧道网卡就是默认路由的网卡：{value}", "Tunnel interface is the default route's: {value}")
        case .dvDiagDNS: return ("DNS 由守护进程回答：{value}", "DNS answered by the daemon: {value}")
        case .dvDiagExit: return ("出口地址一致：{value}", "Exit address matches: {value}")
        case .dvDiagSplit: return ("分流名单可读：{value}", "Split-tunnel list readable: {value}")
        case .dvYes: return ("是", "yes")
        case .dvNo: return ("否", "no")
        case .dvUnknown: return ("未知", "unknown")
        case .dvDiagSection: return ("VPN 客户端", "VPN client")

        // The environment check, where its own words are those of another kind of client
        case .dvEnvTunnel: return ("VPN：去往互联网的流量走隧道网卡。", "VPN: traffic to the internet goes through a tunnel interface.")
        case .dvEnvConnect:
            return ("在 {client} 里连接 VPN，让所有应用的流量都进入隧道。", "Connect the VPN in {client}, so that every app's traffic enters the tunnel.")
        case .dvEnvDNS:
            return ("在 {client} 的设置里关掉“使用自定义 DNS 服务器”，并退出这台 Mac 上其他接管 DNS 的程序，让 DNS 由 {client} 转发进隧道。",
                    "In {client}'s settings, turn off “Use custom DNS server”, and quit other programs on this Mac that take over DNS, so that {client} forwards DNS into the tunnel.")
        case .dvEnvDNSOwned:
            return ("DNS：系统的 DNS 查询由 {client} 在这台 Mac 上回答，并转发进它的隧道。",
                    "DNS: the system's DNS queries are answered on this Mac by {client}, which forwards them into its tunnel.")
        default: return automation(key)
        }
    }
}
