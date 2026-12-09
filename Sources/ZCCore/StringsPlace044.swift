import Foundation

// The texts of 0.4.4: the appearance setting, and the leak test's lines of where the Mac really
// is. Each line says the conclusion, never the code it was drawn from: no country code, no
// region code of the Mac, no storefront, no network name, no count of saved networks.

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
            return ("Wi‑Fi 国家代码：附近 Wi‑Fi 广播的国家与 VPN 出口不同。",
                    "Wi‑Fi country: Nearby Wi‑Fi networks announce a country other than your VPN location's.")
        case .envWiFiCountrySame:
            return ("Wi‑Fi 国家代码：附近 Wi‑Fi 广播的国家与 VPN 出口相同。",
                    "Wi‑Fi country: Nearby Wi‑Fi networks announce your VPN location's country.")
        case .envWiFiCountryOff:
            return ("Wi‑Fi 国家代码：Wi‑Fi 已关闭，读不到附近网络广播的国家。",
                    "Wi‑Fi country: Wi‑Fi is off, so no nearby network announces a country.")
        case .envWiFiCountryNoExit:
            return ("Wi‑Fi 国家代码：附近 Wi‑Fi 广播了所在的国家。暂时无法与 VPN 出口比较。",
                    "Wi‑Fi country: Nearby Wi‑Fi networks announce a country. It can't be compared with your VPN location yet.")
        case .envAdviceWiFiCountry:
            return ("Apple 可能据此判断你所在地区可用的功能。ZoneCloak 无法更改它。关闭 Wi‑Fi 并改用有线网络后，它就不再出现。",
                    "Apple may use it to decide which features are available in your region. ZoneCloak can't change it. Turning off Wi‑Fi and using a wired connection removes it.")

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
            return ("它记录在 Mac 的硬件信息中，无法更改。Apple 可能据此提供或限制某些地区的功能。",
                    "It's recorded in your Mac's hardware and can't be changed. Apple may use it for features limited to some regions.")

        // The App Store storefront.
        case .envStorefrontOther:
            return ("App Store 国家或地区：Apple 账户的国家或地区与 VPN 出口不同，App 可以读到它。",
                    "App Store country: Your Apple Account's country or region differs from your VPN location's. Apps can read it.")
        case .envStorefrontSame:
            return ("App Store 国家或地区：与 VPN 出口相同。", "App Store country: It matches your VPN location's country.")
        case .envStorefrontNoExit:
            return ("App Store 国家或地区：App 可以读到你的 Apple 账户所在的国家或地区。暂时无法与 VPN 出口比较。",
                    "App Store country: Apps can read your Apple Account's country or region. It can't be compared with your VPN location yet.")
        case .envAdviceStorefront:
            return ("更改 Apple 账户的国家或地区。\n前往“系统设置”>“[你的名字]”>“媒体与购买项目”",
                    "Change the country or region of your Apple Account.\nSystem Settings > [your name] > Media & Purchases")

        // What any app reads of the network.
        case .envRouterMACReadable:
            return ("路由器地址：任何 App 都能从这台 Mac 读到路由器的硬件地址，公共 Wi‑Fi 定位数据库可能把它对应到一个地点。",
                    "Router address: Any app can read your router's hardware address from your Mac. Public Wi‑Fi location databases may map it to a place.")
        case .envRouterMACHidden:
            return ("路由器地址：App 读不到路由器的硬件地址。", "Router address: Apps can't read your router's hardware address.")
        case .envAdviceRouterMAC:
            return ("在路由器上运行 VPN 才能避免这一点。", "Running the VPN on your router avoids this.")
        case .envDHCPNamesNetwork:
            return ("本地网络：本地网络分配的 DNS 服务器和域名，任何 App 都能读到，可能透露你的网络服务商。",
                    "Local network: Any app can read the DNS servers and domain your local network handed out. They may reveal your provider.")
        case .envDHCPClean:
            return ("本地网络：本地网络没有分配 DNS 服务器或域名。", "Local network: It handed out no DNS servers or domain.")
        case .envAdviceDHCP:
            return ("ZoneCloak 之后的版本会加入“系统 DNS 跟随 VPN”选项，改用 VPN 的 DNS 服务器。",
                    "A coming version of ZoneCloak adds the option System DNS follows the VPN, which uses the VPN's DNS servers instead.")
        case .envSavedWiFiSome:
            return ("已存储的 Wi‑Fi：App 可以读到这台 Mac 存储的 Wi‑Fi 网络，网络名称可能透露你去过的地方。",
                    "Saved Wi‑Fi networks: Apps can read the Wi‑Fi networks your Mac has saved. Their names can reveal where you've been.")
        case .envSavedWiFiNone:
            return ("已存储的 Wi‑Fi：App 读不到已存储的网络。", "Saved Wi‑Fi networks: Apps can't read any.")
        case .envAdviceSavedWiFi:
            return ("删除不再使用的网络。\n前往“系统设置”>“Wi‑Fi”>“高级”", "Remove networks you no longer use.\nSystem Settings > Wi‑Fi > Advanced")

        // Find My: advice, with nothing to read.
        case .envFindMy:
            return ("查找：家人和朋友在“查找”里看到的位置，可能是 iPhone 共享的位置，与这台 Mac 和 VPN 无关。",
                    "Find My: The location people see in Find My may be the one your iPhone shares, whatever your Mac and VPN do.")
        case .envAdviceFindMy:
            return ("在 iPhone 上关闭“共享我的位置”，或在“查找”中把其他设备设为“我的位置”。",
                    "Turn off Share My Location on your iPhone, or choose another device as My Location in Find My.")

        // The short titles.
        case .ltWiFiCountryOther: return ("附近 Wi‑Fi 的国家与 VPN 出口不同", "Wi‑Fi country differs from your VPN location")
        case .ltWiFiCountrySame: return ("附近 Wi‑Fi 的国家与 VPN 出口相同", "Wi‑Fi country matches your VPN location")
        case .ltWiFiCountryOff: return ("Wi‑Fi 已关闭", "Wi‑Fi is off")
        case .ltWiFiCountryNoExit: return ("暂时无法比较 Wi‑Fi 的国家", "Wi‑Fi country can't be compared yet")
        case .ltDeviceRegionOther: return ("Mac 的销售地区与 VPN 出口不同", "Mac was made for another region")
        case .ltDeviceRegionSame: return ("Mac 的销售地区与 VPN 出口相同", "Mac was made for your VPN location's region")
        case .ltDeviceRegionNoExit: return ("暂时无法比较 Mac 的销售地区", "Mac's sales region can't be compared yet")
        case .ltStorefrontOther: return ("App Store 国家或地区与 VPN 出口不同", "App Store country differs from your VPN location")
        case .ltStorefrontSame: return ("App Store 国家或地区与 VPN 出口相同", "App Store country matches your VPN location")
        case .ltStorefrontNoExit: return ("暂时无法比较 App Store 国家或地区", "App Store country can't be compared yet")
        case .ltRouterMACReadable: return ("App 可读取路由器的硬件地址", "Apps can read your router's address")
        case .ltRouterMACHidden: return ("App 读不到路由器的硬件地址", "Router's address can't be read")
        case .ltDHCPNamesNetwork: return ("App 可读取本地网络分配的 DNS 信息", "Apps can read your local network's DNS details")
        case .ltDHCPClean: return ("本地网络未分配 DNS 信息", "No DNS details from your local network")
        case .ltSavedWiFiSome: return ("App 可读取已存储的 Wi‑Fi 网络", "Apps can read your saved Wi‑Fi networks")
        case .ltSavedWiFiNone: return ("App 读不到已存储的 Wi‑Fi 网络", "No saved Wi‑Fi networks can be read")
        case .ltFindMy: return ("“查找”里的位置可能来自 iPhone", "Find My may show the location your iPhone shares")
        default: return (key.rawValue, key.rawValue)
        }
    }
}
