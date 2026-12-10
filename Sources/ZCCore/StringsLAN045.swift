import Foundation

// The texts of 0.4.5's local-network fixes (workstream B): the three new rows of Privacy Fixes,
// the Leak Test's lines of what the local network shows, and the overview's offer of the new
// fixes. Each says the conclusion, never what it was drawn from: no address, no domain, no
// network or service name, no hardware address.

extension Strings {
    /// `nil` for a key this table does not have (`Strings.template` then asks the others).
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func lan045(_ key: StringKey) -> (zh: String, en: String)? {
        switch key {
        // The Leak Test: the country macOS worked out (countryd).
        case .ltEstimatedCountrySame: return ("macOS 推算的所在国家与 VPN 位置一致", "macOS's country estimate matches")
        case .ltEstimatedCountryOther: return ("macOS 推算你在另一个国家", "macOS estimates you're in another country")
        case .ltEstimatedCountryNoExit: return ("App 能读到 macOS 推算的所在国家", "Apps can read macOS's country estimate")
        case .envEstimatedCountrySame: return ("macOS 根据定位和附近的无线局域网推算出的国家，与 VPN 位置的国家相同。",
                                               "The country macOS worked out from Location Services and nearby Wi‑Fi is your VPN location's.")
        case .envEstimatedCountryOther:
            return ("macOS 根据定位和附近的无线局域网推算出你所在的国家，并存在任何 App 都能读的地方。它与 VPN 位置的国家不同，Apple 的功能也会参考它。",
                    "Your Mac works out which country you're in from Location Services and nearby Wi‑Fi, and keeps it where any app can read it. It differs from your VPN location's, and Apple's features go by it too.")
        case .envEstimatedCountryNoExit:
            return ("macOS 根据定位和附近的无线局域网推算出你所在的国家，并存在任何 App 都能读的地方。VPN 位置确认后才能比较。",
                    "Your Mac works out which country you're in from Location Services and nearby Wi‑Fi, and keeps it where any app can read it. It can be compared once your VPN location is confirmed.")
        case .envAdviceEstimatedCountry:
            return ("关闭定位服务（隐私修复会关），能用有线网络时关闭无线局域网。macOS 之后不再有新的依据，但会保留上一次的结果。",
                    "Turn off Location Services (Privacy Fixes does) and, where you can use a wired network, Wi‑Fi. macOS then has nothing new to go by, though it keeps its last result.")

        // Privacy Fixes: titles.
        case .fxRouterBlock: return ("阻止 App 向路由器查询公网地址", "Block apps from asking the router for your public address")
        case .fxTimeServer: return ("使用中性的时间服务器", "Use a neutral time server")
        case .fxLeasePin: return ("隐藏本地网络下发的信息", "Hide what your local network hands out")

        // Done.
        case .fdRouterBlock:
            return ("助手已阻止这台 Mac 向路由器发送 NAT-PMP、PCP 和 UPnP 查询，App 无法借此得知 VPN 之外的公网地址。开启期间，这台 Mac 上的 App 也无法通过 UPnP 发现局域网里的电视、音箱、媒体服务器和部分打印机；关闭后即恢复。",
                    "The helper blocks NAT-PMP, PCP and UPnP requests from your Mac to the router, so apps can't learn your public address outside the VPN that way. While it's on, apps on your Mac also can't find TVs, speakers, media servers and some printers on your network by UPnP discovery. Turning it off brings that back.")
        case .fdTimeServer:
            return ("助手已把网络时间服务器改为 Apple 的通用服务器，不再使用指向某个地区的服务器。",
                    "The helper set the network time server to Apple's general one instead of a regional one.")
        case .fdLeasePin:
            return ("助手已把本地网络分配的地址固定为手动设置，App 读不到网络下发的 DNS 服务器和域名。租约到期前，助手会重新向网络申请一次，再固定下来。",
                    "The helper keeps the address your local network gave your Mac as a manual setting, so apps can't read the DNS servers and domain it hands out. Before the lease runs out, the helper asks the network again and keeps the new one.")

        // Could not be done here.
        case .fhRouterBlock:
            return ("助手无法在这台 Mac 上加入阻止规则。可以在路由器上关闭 UPnP 和 NAT-PMP。",
                    "The helper can't add the blocking rule on this Mac. You can turn off UPnP and NAT-PMP on your router.")
        case .fhTimeServer:
            return ("助手无法更改网络时间服务器。可以手动改为 time.apple.com。\n前往“系统设置”>“通用”>“日期与时间”",
                    "The helper can't change the network time server. You can set it to time.apple.com by hand.\nSystem Settings > General > Date & Time")
        case .fhLeasePin:
            return ("助手无法在这台 Mac 上固定本地网络的设置，已恢复为自动获取。可以让路由器只分配它自己的地址作为 DNS，并且不分配域名。",
                    "The helper can't keep your local network's settings on this Mac, so it set them back to automatic. You can set your router to hand out only itself for DNS, and no domain name.")

        // Waiting.
        case .fpRouterBlock:
            return ("等待一个可用的物理网络接口。", "Waiting for a network interface to block requests on.")
        case .fpLeasePin:
            return ("等待一个由路由器自动分配地址的网络。", "Waiting for a network whose router gives your Mac its address.")

        // Off, with Turn On….
        case .fnRouterBlockOff:
            return ("开启后，这台 Mac 上的 App 无法向路由器询问 VPN 之外的公网地址，也无法通过 UPnP 发现局域网里的电视、音箱、媒体服务器和部分打印机。开启需要管理员密码。",
                    "When on, apps on your Mac can't ask your router for your public address outside the VPN, and can't find TVs, speakers, media servers and some printers on your network by UPnP discovery. Turning it on requires an administrator password.")
        case .fnTimeServerOff:
            return ("开启后，指向某个地区的网络时间服务器会改为 Apple 的通用服务器。开启需要管理员密码。",
                    "When on, a regional network time server is replaced with Apple's general one. Turning it on requires an administrator password.")
        case .fnLeasePinOff:
            return ("开启后，助手把本地网络分配的地址固定为手动设置，App 就读不到网络下发的 DNS 服务器和域名。网络变化时会立即恢复为自动获取。开启需要管理员密码。",
                    "When on, the helper keeps the address your local network gives your Mac as a manual setting, so apps can't read the DNS servers and domain the network hands out. When the network changes, it goes back to automatic at once. Turning it on requires an administrator password.")

        // The overview's offer of the new fixes (0.4.5): one administrator for all of them.
        case .todoNewFixesTitle: return ("有新的隐私加固可用", "New privacy fixes are available")
        case .todoNewFixesText:
            return ("ZoneCloak 现在还能阻止 App 向路由器查询公网地址，并使用中性的时间服务器。开启期间，App 无法通过 UPnP 发现局域网里的电视、音箱、媒体服务器和部分打印机。",
                    "ZoneCloak can now stop apps from asking your router for your public address, and use a neutral time server. While on, apps can't find TVs, speakers, media servers and some printers on your network by UPnP discovery.")
        case .btnTurnOnNewFixes: return ("开启…", "Turn On…")
        case .btnNotNow: return ("以后再说", "Not Now")

        // The Leak Test: what the local network hands out (DHCP), judged.
        case .envDHCPRouterOnly:
            return ("本地网络：只分配了路由器自己的地址作为 DNS，没有透露服务商的域名。",
                    "Local network: It hands out only your router's own address for DNS, and no domain that names a provider.")
        case .envDHCPDetails:
            return ("本地网络：分配的 DNS 服务器或域名可能透露你的网络服务商和大致位置，任何 App 都能读到。",
                    "Local network: The DNS servers or domain it hands out can reveal your provider and rough location. Any app can read them.")
        case .envAdviceDHCPDetails:
            return ("在“隐私加固”中开启“隐藏本地网络下发的信息”；或在路由器上只分配路由器自己（或公共 DNS）作为 DNS，并且不分配域名。",
                    "Turn on Hide what your local network hands out in Privacy Fixes. Or set your router to hand out itself or a public DNS server for DNS, and no domain name.")
        case .envDHCPPinned:
            return ("本地网络：助手已把网络设置固定为手动，App 读不到网络下发的信息。",
                    "Local network: The helper keeps your network settings by hand, so apps can't read what the network hands out.")
        case .envDHCPPinnedNetworkDNS:
            return ("本地网络：网络下发的信息已隐藏，但路由器不应答 DNS 查询，这台 Mac 仍在使用网络分配的 DNS 服务器。",
                    "Local network: What the network hands out is hidden, but the router doesn't answer DNS queries, so your Mac still uses the DNS servers the network handed out.")
        case .envAdviceDNSFollowOn:
            return ("在“隐私加固”中开启“系统 DNS 跟随 VPN”。", "Turn on System DNS follows the VPN in Privacy Fixes.")

        // The Leak Test: the Wi‑Fi hardware address.
        case .envWiFiHardwareAddress:
            return ("无线局域网地址：当前无线局域网看到的是这台 Mac 真实的硬件地址。",
                    "Wi‑Fi address: The current Wi‑Fi network sees your Mac's real hardware address.")
        case .envWiFiPrivateAddress:
            return ("无线局域网地址：当前无线局域网看到的是私有地址，而不是真实的硬件地址。",
                    "Wi‑Fi address: The current Wi‑Fi network sees a private address, not your Mac's hardware address.")
        case .envAdviceWiFiAddress:
            return ("把“私有无线局域网地址”设为“固定”或“轮换”。\n前往“系统设置”>“无线局域网”>当前网络的“详细信息…”",
                    "Set Private Wi‑Fi Address to Fixed or Rotating.\nSystem Settings > Wi‑Fi > Details… of the current network")

        // The Leak Test: the router's answer to a request for the public address (NAT-PMP).
        case .envRouterPublicAnswers:
            return ("公网地址：App 可以向路由器查询 VPN 之外的公网地址，路由器会回答。",
                    "Public address: Apps can ask your router for your public address outside the VPN, and it answers.")
        case .envRouterPublicBlocked:
            return ("公网地址：助手已阻止 App 向路由器查询公网地址。",
                    "Public address: The helper stops apps from asking your router for your public address.")
        case .envRouterPublicQuiet:
            return ("公网地址：路由器没有回答公网地址的查询。", "Public address: Your router didn't answer a request for your public address.")
        case .envAdviceRouterPublic:
            return ("在“隐私加固”中开启“阻止 App 向路由器查询公网地址”，并在路由器上关闭 UPnP 和 NAT-PMP。",
                    "Turn on Block apps from asking the router for your public address in Privacy Fixes, and turn off UPnP and NAT-PMP on your router.")

        // Short titles.
        case .ltDHCPRouterOnly: return ("本地网络只分配了路由器作为 DNS", "Your network hands out only the router for DNS")
        case .ltDHCPDetails: return ("本地网络下发的信息可能透露位置", "Local network details can reveal where you are")
        case .ltDHCPPinned: return ("本地网络下发的信息已隐藏", "What your local network hands out is hidden")
        case .ltDHCPPinnedNetworkDNS: return ("仍在使用网络分配的 DNS 服务器", "Still using the network's DNS servers")
        case .ltWiFiHardwareAddress: return ("无线局域网使用真实硬件地址", "Wi‑Fi uses your real hardware address")
        case .ltWiFiPrivateAddress: return ("无线局域网使用私有地址", "Wi‑Fi uses a private address")
        case .ltRouterPublicAnswers: return ("App 可以向路由器查询你的公网地址", "Apps can ask your router for your public address")
        case .ltRouterPublicBlocked: return ("已阻止向路由器查询公网地址", "Router address queries are blocked")
        case .ltRouterPublicQuiet: return ("路由器不回答公网地址查询", "Your router doesn't tell your public address")

        default: return nil
        }
    }
}
