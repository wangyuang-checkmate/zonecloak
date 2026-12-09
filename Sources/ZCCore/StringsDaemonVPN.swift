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
            return ("{client} 未连接，或流量未经过它的隧道。请点按“连接”。如果已显示为已连接，请在 {client} 中断开后重新连接。",
                    "{client} isn't connected, or your traffic isn't going through its tunnel. Click Connect. If it already shows as connected, disconnect and reconnect in {client}.")
        case .dvBtnConnect: return ("连接", "Connect")
        case .dvExcludedTitle: return ("将 {apps} 移出 {client} 的分流", "Remove {apps} from Split Tunneling in {client}")
        case .dvExcludedText:
            return ("{client} 的分流排除了 {apps}，其流量不经过 VPN。请在 {client} 的“分流”设置中取消排除。在此之前，受保护的 App 会保持暂停。",
                    "{client} keeps {apps} out of the VPN with split tunneling. Remove the exclusion in {client}'s split tunneling settings. Until then, protected apps stay paused.")
        case .dvDNSTitle: return ("让 {client} 处理 DNS", "Let {client} Handle DNS")
        case .dvDNSText:
            return ("无法确认 DNS 查询经过 VPN。请在 {client} 设置中关闭“使用自定义 DNS 服务器”，并退出其他接管 DNS 的 App（如广告过滤或本地 DNS 工具）。无需在系统设置中手动填写 DNS，{client} 会将其改回。",
                    "Your DNS queries may not go through the VPN. In {client}'s settings, turn off “Use custom DNS server”, then quit other apps that take over DNS, such as ad blockers. Don't set DNS manually in System Settings, because {client} resets it.")
        case .dvIPv6Title: return ("在 {client} 中打开 IPv6", "Turn On IPv6 in {client}")
        case .dvIPv6Text:
            return ("IPv6 流量未经过 VPN，ZoneCloak 也无法在当前网络上关闭 IPv6。请在 {client} 的 VPN 设置中打开“启用 IPv6”，让 IPv6 流量也经由隧道。",
                    "IPv6 traffic isn't going through the VPN, and ZoneCloak couldn't turn IPv6 off on this network. In {client}'s VPN settings, turn on “Enable IPv6” so IPv6 goes through the tunnel too.")
        case .dvNodeTitle: return ("在 {client} 中选定服务器", "Choose a Single Server in {client}")
        case .dvNodeText:
            return ("VPN 出口一直在变化。请在 {client} 中选定具体的城市或服务器，而不只是国家。",
                    "Your VPN location keeps changing. In {client}, choose a specific city or server, not just a country.")
        case .dvAnotherTitle: return ("在 {client} 中更换服务器", "Choose Another Server in {client}")
        case .dvAnotherText:
            return ("无法确定这个服务器的位置。请在 {client} 中更换服务器，然后点按“立即检查”。手动设定时区不会让 App 恢复运行，VPN 出口确认后才会恢复。",
                    "ZoneCloak couldn't find where this server is. Choose another server in {client}, then click Check Now. Setting the time zone manually won't resume your apps. They resume only once your VPN location is verified.")
        case .dvNotTakenTitle: return ("重新连接 {client}", "Reconnect {client}")
        case .dvNotTakenText:
            return ("助手两次未能确认 VPN 出口。常见于服务器与这台 Mac 原时区相同、而 {client} 尚未报告新地址时。请在 {client} 中重新连接后点按“立即检查”，或换用其他地区的服务器。",
                    "The helper couldn't verify your VPN location, twice. This usually happens when the server is in your Mac's own time zone and {client} hasn't reported the new address yet. Reconnect in {client} and click Check Now, or choose a server in another region.")

        // The error state (it blocks all traffic) and a state on its way that does not arrive
        case .dvOpenTitle: return ("打开 {client}", "Open {client}")
        case .dvBlockingTitle: return ("{client} 正在阻止网络连接", "{client} Is Blocking the Network")
        case .dvBlockingText:
            return ("{client} 出错，正在阻止所有网络连接，常见原因是未登录账户或找不到符合设置的服务器。请打开 {client}，按提示登录或更换位置后连接。在此之前，受保护的 App 会保持暂停。",
                    "{client} has an error and is blocking all network traffic. Usually you're not logged in, or no server matches its settings. Open {client}, log in or choose another location, then connect. Until then, protected apps stay paused.")
        case .dvStuckTitle: return ("{client} 连接卡住", "Check {client}")
        case .dvStuckText:
            return ("{client} 停在“正在连接”或“正在断开”已超过 30 秒。请打开 {client} 查看提示；如果一直如此，请断开后重新连接。",
                    "{client} has been connecting or disconnecting for more than 30 seconds. Open {client} to see what's wrong. If it's still stuck, disconnect and reconnect.")

        // Why the apps are frozen, in this client's words
        case .dvRBlocking:
            return ("{client} 出错，正在阻止所有网络连接（例如未登录账户或找不到服务器）。",
                    "{client} has an error and is blocking all network traffic, for example because you're not logged in.")
        case .dvRStuck: return ("{client} 连接或断开已卡住超过 30 秒。", "{client} has been stuck connecting or disconnecting for more than 30 seconds.")
        case .dvRNotConnected: return ("{client} 未连接。", "{client} isn't connected.")
        case .dvRChanging: return ("{client} 正在连接或断开，请稍候。", "{client} is connecting or disconnecting.")
        case .dvRExcluded: return ("有受保护的 App 被 {client} 的分流排除，其流量不经过 VPN。", "{client} keeps a protected app out of the VPN with split tunneling.")

        // The client's section of the Overview
        case .dvStateLabel: return ("状态", "Status")
        case .dvStCarrying: return ("已连接", "Connected")
        case .dvStOtherRoute: return ("已连接，但流量未经由其隧道", "Connected, but traffic isn't using it")
        case .dvStNoInterface: return ("已连接（未读取到隧道网卡）", "Connected (tunnel interface not found)")
        case .dvStConnecting: return ("正在连接", "Connecting")
        case .dvStDisconnecting: return ("正在断开", "Disconnecting")
        case .dvStDisconnected: return ("未连接", "Not connected")
        case .dvStError: return ("出错，正在阻止网络连接", "Error, blocking all traffic")
        case .dvStUnreadable: return ("无法读取", "Can't be read")
        case .dvDNSLabel: return ("DNS", "DNS")
        case .dvDNSForwarded: return ("由 {client} 转发至隧道", "Forwarded into the tunnel by {client}")
        case .dvDNSNotConfirmed: return ("未确认经过 VPN", "Not verified to use the VPN")
        case .dvSplitLabel: return ("分流", "Split tunneling")
        case .dvSplitNone: return ("未排除受保护的 App", "No protected apps excluded")
        case .dvSplitExcluded: return ("{apps} 已被排除，不经过 VPN", "{apps} excluded from the VPN")
        case .dvSplitUnverified: return ("无法读取排除列表", "Couldn't read the excluded apps")
        case .dvLockdownLabel: return ("锁定模式", "Lockdown mode")
        case .dvLockdownOn: return ("已开启", "On")
        case .dvLockdownOff: return ("未开启", "Off")
        case .dvLockdownUnknown: return ("未知", "Unknown")
        case .dvLockdownSuggestion:
            return ("建议在 {client} 中打开“锁定模式”，VPN 断开时会阻止所有网络连接。",
                    "Tip: Turn on Lockdown mode in {client} to block all traffic when the VPN disconnects.")
        case .dvEvDaemonExit: return ("VPN 报告的出口地址与检测结果一致", "Exit address reported by the VPN matches")

        // The Apps page
        case .dvAppExcluded: return ("被 {client} 的分流排除，不经过 VPN", "Kept out of the VPN by split tunneling in {client}")
        case .dvAppsUnverified:
            return ("无法读取 {client} 的分流排除列表，因此无法确认这些 App 都经过 VPN。",
                    "Couldn't read {client}'s split tunneling list, so ZoneCloak can't verify that these apps use the VPN.")

        // After the Connect button
        case .dvMsgConnectAsked: return ("已请求 VPN 连接。", "Asked the VPN to connect.")
        case .dvMsgConnectFailed: return ("无法让 VPN 连接，请打开 VPN 手动连接。", "Couldn't connect the VPN. Open it and connect manually.")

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
        case .dvDiagSection: return ("VPN 客户端", "VPN Client")

        // The environment check, where its own words are those of another kind of client
        case .dvEnvTunnel: return ("VPN：流量经由隧道网卡。", "VPN: Traffic to the internet goes through a tunnel interface.")
        case .dvEnvConnect: return ("在 {client} 中连接 VPN，让所有 App 的流量进入隧道。", "Connect the VPN in {client} so all apps' traffic goes through the tunnel.")
        case .dvEnvDNS:
            return ("在 {client} 设置中关闭“使用自定义 DNS 服务器”，并退出其他接管 DNS 的 App，让 {client} 将 DNS 转发至隧道。",
                    "In {client}'s settings, turn off “Use custom DNS server” and quit other apps that take over DNS, so {client} forwards DNS into the tunnel.")
        case .dvEnvDNSOwned: return ("DNS：系统 DNS 查询由 {client} 在本机处理并转发至隧道。", "DNS: {client} answers your Mac's DNS queries and forwards them into its tunnel.")
        default: return automation(key)
        }
    }
}
