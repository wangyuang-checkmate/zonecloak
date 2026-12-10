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
        default:
            return nil
        }
    }
}
