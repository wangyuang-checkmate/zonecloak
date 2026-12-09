import Foundation

// The texts of the 0.4.3 Apps, Time Zone, Privacy Check and Settings pages and of the About window,
// after the copy rules of StringsRedesign.swift. The short titles of the leak test's lines ("lt…")
// stand for the full lines of the report, which keep their words.

extension Strings {
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func pages043(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .ltVPNTunnel: return ("流量经由 VPN", "VPN carries your traffic")
        case .ltVPNProxyNotListening: return ("系统代理无响应", "VPN proxy isn't responding")
        case .ltVPNOffline: return ("未连接互联网", "No internet connection")
        case .ltVPNNone: return ("流量未经过 VPN", "VPN isn't carrying your traffic")
        case .ltVPNUnknown: return ("无法确认流量经由 VPN", "VPN use can't be confirmed")
        case .ltVPNProxyOnly: return ("仅系统代理经由 VPN", "VPN is used only through the system proxy")
        case .ltVPNProxyRemote: return ("流量经由远程代理，未经 VPN", "VPN bypassed by a remote proxy")
        case .ltVPNAutomaticProxy: return ("路由由自动代理决定", "VPN route set by an automatic proxy")
        case .ltIPv6None: return ("没有 IPv6 互联网路由", "No IPv6 route to the internet")
        case .ltIPv6Tunnel: return ("IPv6 流量经由 VPN", "IPv6 goes through the VPN")
        case .ltIPv6Physical: return ("IPv6 流量绕过了 VPN", "IPv6 bypasses the VPN")
        case .ltIPv6Unknown: return ("无法确认 IPv6 路由", "IPv6 route can't be confirmed")
        case .ltIPv6AddressPresent: return ("可读取到公网 IPv6 地址", "A public IPv6 address can be read")
        case .ltIPv6AddressAbsent: return ("VPN 之外没有公网 IPv6 地址", "No public IPv6 address outside the VPN")
        case .ltDNSBound: return ("DNS 绕过了 VPN", "DNS bypasses the VPN")
        case .ltDNSPhysical: return ("DNS 未经过 VPN", "DNS goes around the VPN")
        case .ltDNSUnknown: return ("无法确认 DNS 路由", "DNS route can't be confirmed")
        case .ltDNSLocal: return ("无法确认客户端的 DNS 上游经过 VPN", "Can't confirm your client's DNS uses the VPN")
        case .ltDNSNoRoute: return ("没有通往 DNS 服务器的路由", "No route to the DNS servers")
        case .ltDNSFakeIP: return ("DNS 使用 VPN 内的 Fake-IP", "DNS uses Fake-IP inside the VPN")
        case .ltDNSTunnel: return ("DNS 经由 VPN", "DNS goes through the VPN")
        case .ltZoneIsTarget: return ("系统时区与 VPN 出口一致", "Time zone matches your VPN location")
        case .ltZoneNotTarget: return ("系统时区与 VPN 出口不一致", "Time zone doesn't match your VPN location")
        case .ltZoneNoTarget: return ("ZoneCloak 尚未设定时区", "No time zone set by ZoneCloak yet")
        case .ltZoneLinkUnusual: return ("系统时区设置异常", "Time zone setting looks unusual")
        case .ltCityNone: return ("未找到存储的城市", "No stored city found")
        case .ltCityOther: return ("存储的城市位于其他时区", "Stored city is in another time zone")
        case .ltCityUnreadable: return ("无法读取存储的城市", "Stored city can't be read")
        case .ltCitySame: return ("存储的城市与时区一致", "Stored city matches the time zone")
        case .ltLocationOn: return ("定位服务已打开", "Location Services is on")
        case .ltLocationOff: return ("定位服务已关闭", "Location Services is off")
        case .ltLocationUnknown: return ("无法读取定位服务状态", "Location Services can't be read")
        case .ltAutomaticZoneMoot: return ("自动设定时区不起作用", "Automatic time zone can't change the zone")
        case .ltAutomaticZoneOn: return ("自动设定时区已打开", "Automatic time zone is on")
        case .ltAutomaticZoneOff: return ("自动设定时区已关闭", "Automatic time zone is off")
        case .ltAutomaticZoneOldRecord: return ("无法确认自动设定时区", "Automatic time zone can't be confirmed")
        case .ltAutomaticZoneUnknown: return ("无法读取自动设定时区", "Automatic time zone can't be read")
        case .ltComputerNamePersonal: return ("电脑名称可能包含人名", "Computer name may include a person's name")
        case .ltComputerNameGeneric: return ("电脑名称不含人名", "Computer name is generic")
        case .ltComputerNameUnknown: return ("无法读取电脑名称", "Computer name can't be read")
        case .ltSIPOn: return ("系统完整性保护已打开", "System Integrity Protection is on")
        case .ltSIPOff: return ("系统完整性保护已关闭", "System Integrity Protection is off")
        case .ltSIPUnknown: return ("无法读取系统完整性保护状态", "System Integrity Protection can't be read")
        case .appsStatePaused: return ("已暂停", "Paused")
        case .appsStateNotRunning: return ("未打开", "Not open")
        case .appsChildrenMarker: return ("+ 由它打开的程序", "+ helper processes")
        case .appsLocalNetworkInfo:
            return ("本地网络：有这项权限的 App 可以绕过 VPN，向路由器询问你的公网 IP 地址。ZoneCloak 读不到它是否有这项权限；可在“系统设置”>“隐私与安全性”>“本地网络”中关掉。",
                    "Local Network: with this permission an app can ask your router for your public IP address, around the VPN. ZoneCloak can't see whether it has it; turn it off in System Settings > Privacy & Security > Local Network.")
        case .appsChildrenInfo:
            // As `FreezeScope` decides: what the app starts inside its coalition (a terminal's
            // tools included) is paused with the switch off; on adds the children outside a known
            // coalition; programs of the system (a shell, ssh) are never paused by the switch.
            return ("同时暂停它打开的、macOS 未标明归属的程序；系统自带的程序（如 shell、ssh）除外。",
                    "Also pauses programs it opens that macOS doesn't assign to any app, but never programs that come with macOS, such as a shell or ssh.")
        case .appsRemoveFootnote: return ("移除 App 需要管理员密码。", "Removing an app asks for an administrator password.")
        case .btnAddApps_one: return ("添加 {count} 个 App", "Add {count} App")
        case .btnAddApps_other: return ("添加 {count} 个 App", "Add {count} Apps")
        case .btnProtectApps_one: return ("保护 {count} 个 App", "Protect {count} App")
        case .btnProtectApps_other: return ("保护 {count} 个 App", "Protect {count} Apps")
        case .zoneFootnote: return ("受保护的 App 仍需出口确认后才会运行。", "Apps stay paused until your VPN location is verified.")
        case .checkLastRun: return ("{when}检查", "Last run {when}")
        case .checkCaption: return ("只读检查，不会向外发送任何内容。", "Read-only. Nothing leaves your Mac.")
        case .checksPassed_one: return ("{count} 项检查正常", "{count} check passed")
        case .checksPassed_other: return ("{count} 项检查正常", "{count} checks passed")
        case .checkIssues_one: return ("{count} 项问题", "{count} issue")
        case .checkIssues_other: return ("{count} 项问题", "{count} issues")
        case .checkWarnings_one: return ("{count} 项需留意", "{count} warning")
        case .checkWarnings_other: return ("{count} 项需留意", "{count} warnings")
        case .checkFound: return ("发现 {list}", "{list}")
        case .chCount_one: return ("{count} 项", "{count} item")
        case .chCount_other: return ("{count} 项", "{count} items")
        case .autoRestartCaption: return ("仅限在后台运行且没有未存储内容的 App。", "Only apps in the background with no unsaved work.")
        case .regionCaption:
            return ("数字、日期和单位格式跟随 VPN 出口，系统语言不变。",
                    "Number, date and unit formats follow your VPN location. Your language doesn't change.")
        case .btnUninstall: return ("卸载 ZoneCloak…", "Uninstall ZoneCloak…")
        case .btnQuitEllipsis: return ("退出 ZoneCloak…", "Quit ZoneCloak…")
        case .confirmRestartDetail_one:
            return ("这个 App 会退出并重新打开。无痕窗口、未提交的表单、下载和通话可能中断。",
                    "The app quits and opens again. Private windows, unsent forms, downloads and calls in progress may be lost.")
        case .confirmRestartDetail_other:
            return ("这些 App 会退出并重新打开。无痕窗口、未提交的表单、下载和通话可能中断。",
                    "The apps quit and open again. Private windows, unsent forms, downloads and calls in progress may be lost.")
        case .abNotices: return ("第三方声明", "Third-Party Notices")
        default: return place044(key)
        }
    }
}
