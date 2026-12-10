import Foundation

// The texts of 0.4.6's workstream B: the browsers' WebRTC fix and the new lines of the Leak Test.
// Like 0.4.5's, each says the conclusion and what to do, never what it was drawn from: no
// address, no country, no network, service, printer, certificate or browser profile name.

extension Strings {
    /// `nil` for a key this table does not have (`Strings.template` then asks the others).
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func names046(_ key: StringKey) -> (zh: String, en: String)? {
        switch key {
        // "Browsers' WebRTC stays in the VPN": a fix of Privacy Fixes, opt-in.
        case .fxBrowserWebRTC: return ("浏览器的 WebRTC 不绕过 VPN", "Browsers' WebRTC stays in the VPN")
        case .fnBrowserWebRTCOff:
            return ("开启后，助手为 Chrome 和 Firefox 写入 WebRTC 策略，网页通话不再绕过 VPN 透露这台 Mac 和本地网络的地址；关闭后恢复原来的设置。代价：浏览器会显示“由你的单位管理”；严格模式下部分视频通话会改走 TCP 或连不上。写入后需要重新打开浏览器。",
                    "When on, the helper writes WebRTC policies for Chrome and Firefox, so web calls no longer reveal your Mac's and your local network's addresses around the VPN. Turning it off puts the original settings back. The cost: the browsers say they're managed by your organization, and in strict mode some video calls go over TCP or don't connect. Reopen the browsers once it's written.")
        case .fdBrowserWebRTC:
            return ("Chrome 和 Firefox 的网页通话只经 VPN 连接，不透露这台 Mac 的地址。重新打开浏览器后生效；关闭后恢复原来的设置。",
                    "Web calls in Chrome and Firefox connect only through the VPN and don't reveal your Mac's addresses. It takes effect once you reopen the browsers; turning it off puts the original settings back.")
        case .fhBrowserWebRTC:
            return ("助手无法在这台 Mac 上为浏览器写入 WebRTC 策略：读不到浏览器的设置，或 Firefox 的策略由更高一级（通常是你的单位）管理。可以在浏览器中使用限制 WebRTC 的扩展。",
                    "The helper can't write the WebRTC policies on this Mac: the browsers' settings can't be read, or Firefox's policies are managed at a higher level, usually by your organization. You can use a browser extension that limits WebRTC.")
        case .fpBrowserWebRTC:
            return ("等待写入。写入后需要重新打开浏览器。", "Waiting to be written. Reopen the browsers once it's written.")

        // The Leak Test (EnvironmentNames046.swift).
        case .envRADNSReadable:
            return ("IPv6 路由器通告：路由器通告里的 DNS 和搜索域，任何 App 都能读到，可能透露你的网络服务商和大致位置。",
                    "IPv6 router advertisement: Any app can read the DNS server and search domain your router advertises over IPv6. They can reveal your provider and rough location.")
        case .envRADNSOff:
            return ("IPv6 路由器通告：无线局域网和以太网上的 IPv6 已关闭，App 读不到路由器通告里的 DNS 和搜索域。",
                    "IPv6 router advertisement: IPv6 is off on Wi‑Fi and Ethernet, so apps can't read the DNS details your router advertises.")
        case .envAdviceRADNS:
            return ("在“隐私加固”中开启“在无线局域网和以太网上关闭 IPv6”。", "Turn on IPv6 off on Wi‑Fi and Ethernet in Privacy Fixes.")
        case .ltRADNSReadable: return ("App 可读取路由器通告的 DNS 信息", "Apps can read your router's advertised DNS")
        case .ltRADNSOff: return ("路由器通告的 DNS 信息读不到", "Router-advertised DNS can't be read")

        case .envCaptiveProbe:
            return ("网络探测：连上无线局域网时，macOS 会绕开 VPN、直接向 Apple 发一次探测（captive.apple.com），用来判断是否需要网页登录。",
                    "Network probe: When your Mac joins a Wi‑Fi network, macOS sends one probe straight to Apple (captive.apple.com), around the VPN, to see whether the network needs a web sign-in.")
        case .envAdviceCaptive:
            return ("ZoneCloak 在 CI 上无法证实关掉它的办法有效，所以 0.4.6 不改它。要避开它：用有线网络，或开启“保护开启时关闭无线局域网”。",
                    "ZoneCloak couldn't confirm in its tests that turning it off works, so 0.4.6 leaves it alone. To avoid it, use a wired network, or turn on Wi‑Fi off while protected.")
        case .ltCaptiveProbe: return ("系统会绕开 VPN 探测网络", "macOS probes the network around the VPN")

        case .envNamesTelling:
            return ("名称：网络位置、VPN 配置或代理自动配置地址里有像地名或人名的名字，任何 App 都能读到。",
                    "Names: A network location, a VPN configuration or the automatic proxy configuration address has a name that looks like a place or a person. Any app can read it.")
        case .envNamesNeutral:
            return ("名称：网络位置、VPN 配置和代理自动配置地址里没有像地名或人名的名字。",
                    "Names: No network location, VPN configuration or automatic proxy configuration address looks like a place or a person.")
        case .envAdviceNames:
            // [需核实] the path to Edit Locations on macOS 15, 26 and 27.
            return ("网络位置：在“系统设置”>“网络”中点按“…”>“位置”>“编辑位置”改名。VPN 配置：在提供它的 VPN App 中改名。代理自动配置地址：在“系统设置”>“网络”> 所用网络 >“详细信息”>“代理”中查看。",
                    "Network locations: rename them in System Settings > Network, under … > Locations > Edit Locations. VPN configurations: rename them in the VPN app that made them. The automatic proxy configuration address: System Settings > Network > your network > Details > Proxies.")
        case .ltNamesTelling: return ("有名字像地名或人名", "A name looks like a place or a person")
        case .ltNamesNeutral: return ("名字里没有地名或人名", "No name looks like a place or a person")

        case .envPrintersTelling:
            return ("打印机：有打印机的名字或位置说明像地名或人名。任何 App 都能读到打印机的名字和位置说明。",
                    "Printers: A printer's name or location looks like a place or a person. Any app can read printers' names and locations.")
        case .envPrintersReadable:
            return ("打印机：任何 App 都能读到打印机的名字和位置说明。", "Printers: Any app can read your printers' names and locations.")
        case .envAdvicePrinters:
            return ("在“系统设置”>“打印机与扫描仪”中选中打印机，改用不含地点或人名的名字，并清空“位置”。",
                    "In System Settings > Printers & Scanners, select the printer, give it a name without a place or a person in it, and clear its Location.")
        case .ltPrintersTelling: return ("打印机的名字像地名或人名", "A printer's name looks like a place or a person")
        case .ltPrintersReadable: return ("App 可读取打印机的名字", "Apps can read your printers' names")

        case .envUserRoots:
            return ("根证书：装着你自己添加的根证书：它能看到经过它的加密流量，也可能透露公司或地区。",
                    "Root certificates: A root certificate that you or someone else added is installed. It can see encrypted traffic that passes through it, and may reveal your company or region.")
        case .envAdviceUserRoots:
            return ("在“钥匙串访问”中查看“系统”和“登录”钥匙串里的证书，删除不再需要的；公司的 Mac 请先问管理员。",
                    "Check the certificates in the System and login keychains in Keychain Access, and delete those you no longer need. On a company Mac, ask your administrator first.")
        case .ltUserRoots: return ("装着自己添加的根证书", "A root certificate was added")

        case .envBonjour:
            return ("Bonjour：局域网里其他设备通过 Bonjour 广播的名字（例如“某某的 iPhone”），任何 App 不需授权就能读到。",
                    "Bonjour: Any app can read, without asking, the names other devices on your network announce over Bonjour (such as “Someone's iPhone”).")
        case .envAdviceBonjour: return ("不要给受保护的 App“本地网络”权限。", "Don't give protected apps the Local Network permission.")
        case .ltBonjour: return ("App 可读取附近设备的名字", "Apps can read nearby devices' names")
        case .appsBonjourInfo:
            return ("Bonjour：局域网里其他设备广播的名字（例如“某某的 iPhone”），App 不需授权就能读到。不要给这个 App“本地网络”权限。",
                    "Bonjour: any app can read, without asking, the names other devices on your network announce (such as “Someone's iPhone”). Don't give this app the Local Network permission.")

        case .envBrowserCountrySame:
            return ("浏览器记着的国家：与 VPN 出口一致。", "Browser country: The country your browsers remember matches your VPN location.")
        case .envBrowserCountryOther:
            return ("浏览器记着的国家：浏览器记着另一个国家，网站可能据此判断你在哪里。",
                    "Browser country: A browser remembers another country, and websites may go by it.")
        case .envBrowserCountryNoExit:
            return ("浏览器记着的国家：浏览器记着一个国家，暂时无法与 VPN 出口比较。",
                    "Browser country: A browser remembers a country. It can't be compared with your VPN location yet.")
        case .envAdviceBrowserCountry:
            return ("退出 Chrome 后可以重置它记着的国家，下次连着 VPN 打开时它会重新判断。Firefox 记着的搜索地区可在 about:config 的 browser.search.region 中更改。",
                    "Once Chrome is closed, the country it remembers can be reset; it works it out again the next time it opens over the VPN. Firefox's search region can be changed at browser.search.region in about:config.")
        case .ltBrowserCountrySame: return ("浏览器记着的国家与 VPN 出口一致", "Browser country matches your VPN location")
        case .ltBrowserCountryOther: return ("浏览器记着另一个国家", "A browser remembers another country")
        case .ltBrowserCountryNoExit: return ("浏览器记着一个国家", "A browser remembers a country")

        // What ZoneCloak can't hide: the window's own lines (spec §3).
        case .chCaptiveProbe:
            return ("连上无线局域网时，macOS 会绕开 VPN 向 Apple 发一次网络探测（captive.apple.com）。可以在你的 Mac 上确认：连接无线局域网时，用抓包工具查看无线局域网网卡上发往 captive.apple.com 的请求。",
                    "When your Mac joins a Wi‑Fi network, macOS sends a network probe to Apple (captive.apple.com) around the VPN. You can check on your Mac: capture packets on the Wi‑Fi interface while joining a network, and look for requests to captive.apple.com.")
        case .chWiFiCountry:
            return ("附近无线局域网信号里的国家码：只有关掉无线局域网才藏得住。", "The country code in nearby Wi‑Fi signals: only turning Wi‑Fi off hides it.")
        case .chSystemTraits:
            return ("输入法、键盘布局、已安装的字体、Siri 的语言，以及崩溃报告里的 UTC 偏移，都可能透露你来自哪里。",
                    "Input methods, keyboard layouts, installed fonts, Siri's language and the UTC offsets in crash reports can all hint at where you're from.")
        default:
            return nil
        }
    }
}
