import Foundation

// The texts of 0.4.4: the appearance setting, and the leak test's lines of where the Mac really
// is. Each line says the conclusion, never the code it was drawn from: no country code, no
// region code of the Mac, no network name, no count of saved networks.

extension Strings {
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func place044(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .appearanceTitle: return ("外观", "Appearance")
        case .appearanceSystem: return ("跟随系统", "System")
        case .appearanceLight: return ("浅色", "Light")
        case .appearanceDark: return ("深色", "Dark")

        case .wEnvPlaceSection: return ("这台 Mac 实际在哪里", "Where Your Mac Really Is")

        // Wi‑Fi country (802.11d): what the networks nearby announce.
        case .envWiFiCountryOther:
            return ("无线局域网国家代码：附近无线局域网广播的国家与 VPN 出口不同。",
                    "Wi‑Fi country: Nearby Wi‑Fi networks announce a country other than your VPN location's.")
        case .envWiFiCountrySame:
            return ("无线局域网国家代码：附近无线局域网广播的国家与 VPN 出口相同。",
                    "Wi‑Fi country: Nearby Wi‑Fi networks announce your VPN location's country.")
        case .envWiFiCountryOff:
            return ("无线局域网国家代码：无线局域网已关闭，读不到附近网络广播的国家。",
                    "Wi‑Fi country: Wi‑Fi is off, so no nearby network announces a country.")
        case .envWiFiCountryNoExit:
            return ("无线局域网国家代码：附近无线局域网广播了所在的国家，暂时无法与 VPN 出口比较。",
                    "Wi‑Fi country: Nearby Wi‑Fi networks announce a country. It can't be compared with your VPN location yet.")
        case .envAdviceWiFiCountry:
            return ("Apple 可能据此判断你所在地区可用的功能。改不了：开启“保护开启时关闭无线局域网”（需要有线网络）。这一项只能在你的 Mac 上确认。",
                    "Apple may use it to decide which features are available in your region. It can't be changed: turn on Wi‑Fi off while protected (needs a wired network). This can only be confirmed on your Mac.")

        // The region the Mac was made for.
        case .envDeviceRegionOther:
            return ("销售地区：这台 Mac 是为其他国家或地区生产的，与 VPN 出口不同。",
                    "Sales region: Your Mac was made for a country or region other than your VPN location's.")
        case .envDeviceRegionSame:
            return ("销售地区：这台 Mac 是为 VPN 出口所在的国家或地区生产的。",
                    "Sales region: Your Mac was made for your VPN location's country or region.")
        case .envDeviceRegionNoExit:
            return ("销售地区：任何 App 都能读到这台 Mac 是为哪个国家或地区生产的。暂时无法与 VPN 出口比较。",
                    "Sales region: Any app can read which country or region your Mac was made for. It can't be compared with your VPN location yet.")
        case .envAdviceDeviceRegion:
            return ("任何 App 都能从 Mac 的硬件信息中读到它，Apple 可能据此提供或限制某些地区的功能。在“隐私加固”中开启“Mac 的地区跟随 VPN”，可让 Mac 报告 VPN 出口的地区（需要已关闭系统完整性保护）。",
                    "Any app can read it from your Mac's hardware information, and Apple may use it for features limited to some regions. Turn on Mac's region follows the VPN in Privacy Fixes to make your Mac report your VPN location's region (needs System Integrity Protection off).")

        // What any app reads of the network.
        case .envRouterMACReadable:
            return ("路由器地址：任何 App 都能读到路由器的硬件地址，它可能被公开的无线局域网定位库查到。",
                    "Router address: Any app can read your router's hardware address, and public Wi‑Fi location databases may look it up.")
        case .envRouterMACHidden:
            return ("路由器地址：App 读不到路由器的硬件地址。", "Router address: Apps can't read your router's hardware address.")
        case .envAdviceRouterMAC:
            return ("改不了；办法是网络结构上的：前面再加一台旅行路由器，或把 VPN 放在路由器上。",
                    "It can't be changed on your Mac. The way around it is in how your network is set up: put a travel router in front, or run the VPN on your router.")
        case .envDHCPNamesNetwork:
            return ("本地网络：本地网络分配的 DNS 服务器和域名，任何 App 都能读到，可能透露你的网络服务商。",
                    "Local network: Any app can read the DNS servers and domain your local network handed out. They may reveal your provider.")
        case .envDHCPClean:
            return ("本地网络：本地网络没有分配 DNS 服务器或域名。", "Local network: It handed out no DNS servers or domain.")
        case .envAdviceDHCP:
            return ("在 ZoneCloak 的“隐私加固”中开启“系统 DNS 跟随 VPN”，改用 VPN 的 DNS 服务器。",
                    "Turn on System DNS follows the VPN in ZoneCloak's Privacy Fixes to use the VPN's DNS servers instead.")
        case .envSavedWiFiSome:
            return ("已存储的无线局域网：App 可以读到这台 Mac 存储的无线局域网，网络名称可能透露你去过的地方。",
                    "Saved Wi‑Fi networks: Apps can read the Wi‑Fi networks your Mac has saved. Their names can reveal where you've been.")
        case .envSavedWiFiNone:
            return ("已存储的无线局域网：App 读不到已存储的网络。", "Saved Wi‑Fi networks: Apps can't read any.")
        case .envAdviceSavedWiFi:
            return ("忘记不再使用的网络：点按“忘记网络…”，或前往“系统设置”>“无线局域网”>“高级…”。使用同一 Apple 账户的设备也会忘记它们。",
                    "Forget networks you no longer use: click Forget Networks…, or go to System Settings > Wi‑Fi > Advanced. Devices using the same Apple Account forget them too.")

        // Find My: advice, with nothing to read.
        case .envFindMy:
            return ("查找：家人和朋友在“查找”里看到的位置，可能是 iPhone 共享的位置，与这台 Mac 和 VPN 无关。",
                    "Find My: The location people see in Find My may be the one your iPhone shares, whatever your Mac and VPN do.")
        case .envAdviceFindMy:
            return ("在 iPhone 上关闭“共享我的位置”，或在“查找”中把其他设备设为“我的位置”。",
                    "Turn off Share My Location on your iPhone, or choose another device as My Location in Find My.")

        // System DNS follows the VPN: the row in Privacy Fixes. No server, network or service is named.
        case .fxDNSFollow: return ("系统 DNS 跟随 VPN", "System DNS follows the VPN")
        case .fsDNSOff: return ("未开启", "Off")
        case .fsDNSWaiting: return ("等待 VPN", "Waiting for VPN")
        case .fsDNSInEffect: return ("已生效", "In Effect")
        case .fsDNSRestored: return ("已恢复原设置", "Restored")
        case .fnDNSFollowOff:
            return ("开启后，只要 VPN 承载全部流量，系统的 DNS 查询就交给 VPN，不再发给本地网络的服务器。开启需要管理员密码。",
                    "When on, your Mac's DNS queries go through the VPN instead of to your local network's servers, as long as the VPN carries all traffic. Turning it on requires an administrator password.")
        case .fpDNSFollow:
            return ("等待 VPN 承载全部流量，并在这台 Mac 上应答 DNS 查询。",
                    "Waiting until the VPN carries all traffic and answers DNS queries on your Mac.")
        case .fdDNSFollow:
            return ("助手已让系统的 DNS 查询经由 VPN。VPN 一旦断开，助手会立即恢复原来的设置。",
                    "The helper sends your Mac's DNS queries through the VPN. If the VPN drops, the helper puts the original settings back at once.")
        case .fnDNSFollowRestored:
            return ("VPN 不再承载全部流量，助手已恢复原来的 DNS 设置。VPN 恢复后会再次生效。",
                    "The VPN stopped carrying all traffic, so the helper put the original DNS settings back. It takes effect again once the VPN is back.")
        case .fhDNSFollow:
            return ("助手无法在这台 Mac 上更改网络服务的 DNS 设置。可以手动填写 VPN 的 DNS 服务器。\n前往“系统设置”>“网络”>所用的服务>“详细信息…”>“DNS”",
                    "The helper can't change the DNS settings of your network services on this Mac. You can enter the VPN's DNS servers by hand.\nSystem Settings > Network > [your service] > Details > DNS")
        case .btnTurnOnFix: return ("开启…", "Turn On…")
        case .btnTurnOffFix: return ("关闭…", "Turn Off…")
        case .msgFixTurnedOff: return ("助手正在关闭这项加固。", "The helper is turning the fix off.")
        case .chDHCPPacket:
            return ("连接网络时，Mac 仍会向本地网络申请地址，网络能看到这次申请。",
                    "When your Mac joins a network, it still asks that network for an address, and the network sees the request.")

        // The short titles.
        case .ltWiFiCountryOther: return ("附近无线局域网的国家与 VPN 出口不同", "Wi‑Fi country differs from your VPN location")
        case .ltWiFiCountrySame: return ("附近无线局域网的国家与 VPN 出口相同", "Wi‑Fi country matches your VPN location")
        case .ltWiFiCountryOff: return ("无线局域网已关闭", "Wi‑Fi is off")
        case .ltWiFiCountryNoExit: return ("暂时无法比较无线局域网的国家", "Wi‑Fi country can't be compared yet")
        case .ltDeviceRegionOther: return ("Mac 的销售地区与 VPN 出口不同", "Mac was made for another region")
        case .ltDeviceRegionSame: return ("Mac 的销售地区与 VPN 出口相同", "Mac was made for your VPN location's region")
        case .ltDeviceRegionNoExit: return ("暂时无法比较 Mac 的销售地区", "Mac's sales region can't be compared yet")
        case .ltRouterMACReadable: return ("App 可读取路由器的硬件地址", "Apps can read your router's address")
        case .ltRouterMACHidden: return ("App 读不到路由器的硬件地址", "Router's address can't be read")
        case .ltDHCPNamesNetwork: return ("App 可读取本地网络分配的 DNS 信息", "Apps can read your local network's DNS details")
        case .ltDHCPClean: return ("本地网络未分配 DNS 信息", "No DNS details from your local network")
        case .ltSavedWiFiSome: return ("App 可读取已存储的无线局域网", "Apps can read your saved Wi‑Fi networks")
        case .ltSavedWiFiNone: return ("App 读不到已存储的无线局域网", "No saved Wi‑Fi networks can be read")
        case .ltFindMy: return ("“查找”里的位置可能来自 iPhone", "Find My may show the location your iPhone shares")
        default: return workA045(key)
        }
    }
}
