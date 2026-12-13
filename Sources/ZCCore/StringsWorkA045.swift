import Foundation

// The texts of 0.4.5's region fix and saved Wi‑Fi networks. Like the 0.4.4 lines, each says the
// conclusion and what to do, never a region code, a country of the user's or a network's name.

extension Strings {
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func workA045(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        // "Mac's region follows the VPN": the row in Privacy Fixes.
        case .fxDeviceRegion: return ("Mac 的地区跟随 VPN", "Mac's region follows the VPN")
        case .fnDeviceRegionOff:
            return ("开启后，助手用 ZoneCloak 自带的内核扩展，让 App 从这台 Mac 读到的地区与 VPN 出口一致；关闭后恢复原来的地区。需要已关闭系统完整性保护（SIP）、在启动安全性实用工具中允许管理内核扩展、批准扩展并重新启动一次。仅关闭 SIP 不足以载入扩展。开启需要管理员密码。",
                    "When on, the helper uses ZoneCloak's kernel extension so that apps read your VPN location's region from your Mac. Turning it off puts the original region back. It needs System Integrity Protection off, kernel extension management allowed in Startup Security Utility, approval in Privacy & Security, and a restart. Turning SIP off alone is not enough. Turning it on requires an administrator password.")
        case .fpDeviceRegion:
            return ("等待内核扩展载入，并等待 VPN 出口确认。", "Waiting for the kernel extension to load and for a confirmed VPN location.")
        case .fdDeviceRegion:
            return ("App 从这台 Mac 读到的地区与 VPN 出口一致。VPN 出口所在国家变化时，助手会随之更改；关闭后恢复原来的地区。",
                    "Apps read your VPN location's region from your Mac. The helper changes it when your VPN location's country changes, and puts the original back when you turn it off.")
        case .fhDeviceRegion:
            return ("助手无法在这台 Mac 上更改地区。内核扩展多次未能生效。请检查 SIP 状态、启动安全性实用工具中的“降低安全性”和内核扩展管理选项、系统设置中的扩展批准，并确认已重新启动。",
                    "The helper can't change the region on this Mac: the kernel extension didn't take effect after several tries. Check SIP, Reduced Security and kernel extension management in Startup Security Utility, approval in System Settings, and whether the Mac has restarted.")
        case .fsRegionNeedsYou: return ("需要你操作", "Action Needed")
        case .fkNeedsApproval:
            return ("macOS 正在等待你允许 ZoneCloak 的内核扩展：\n前往“系统设置”>“隐私与安全性”，在有关 ZoneCloak 系统软件的提示旁点按“允许”，然后重新启动 Mac。",
                    "macOS is waiting for you to allow ZoneCloak's kernel extension:\nSystem Settings > Privacy & Security, click Allow next to the note about ZoneCloak's system software, then restart your Mac.")
        case .fkNeedsRestart:
            return ("内核扩展已获允许。重新启动 Mac 后载入，助手随后更改地区。",
                    "The kernel extension is allowed. Restart your Mac to load it; the helper changes the region after the restart.")
        case .fkPolicyForbids:
            return ("这台 Mac 的安全策略不允许第三方内核扩展。在“启动安全性实用工具”中放宽：\n1. 关机，然后按住电源按钮，直到出现“正在载入启动选项”。\n2. 点按“选项”>“继续”，然后选择“实用工具”>“启动安全性实用工具”。\n3. 选择“降低安全性”，并勾选“允许用户管理来自被认可开发者的内核扩展”。\n4. 重新启动，然后前往“系统设置”>“隐私与安全性”点按“允许”，再重新启动一次。",
                    "This Mac's security policy allows no third-party kernel extension. Change it in Startup Security Utility:\n1. Shut down, then press and hold the power button until “Loading startup options” appears.\n2. Click Options > Continue, then choose Utilities > Startup Security Utility.\n3. Choose Reduced Security and select “Allow user management of kernel extensions from identified developers”.\n4. Restart, click Allow in System Settings > Privacy & Security, and restart once more.")
        case .fkNotBundled:
            return ("这份 ZoneCloak 构建时没有附带内核扩展，无法更改地区。", "This copy of ZoneCloak was built without the kernel extension, so the region can't be changed.")
        case .fkFailed:
            return ("内核扩展未能载入；助手每 10 分钟重试一次。仅关闭 SIP 不足以载入扩展。请检查启动安全性实用工具是否允许管理内核扩展、是否已在“隐私与安全性”批准扩展，并在批准后重新启动。如果这些条件已满足，此状态仍无法区分其他载入故障。",
                    "The kernel extension didn't load; the helper retries every 10 minutes. Turning SIP off alone is not enough. Check that Startup Security Utility allows kernel extension management, approve the extension in Privacy & Security, and restart after approval. If these conditions are already met, this status doesn't distinguish other load failures.")
        case .fkInstalling: return ("助手正在安装内核扩展。", "The helper is installing the kernel extension.")

        // The leak test's line of the region the Mac reports.
        case .envDeviceRegionFollows:
            return ("销售地区：这台 Mac 向 App 报告的地区就是 VPN 出口所在的国家或地区。",
                    "Sales region: Your Mac reports the region of your VPN location.")
        case .ltDeviceRegionFollows: return ("Mac 报告的地区与 VPN 出口一致", "Your Mac reports the region of your VPN location")
        case .envDeviceRegionFallback:
            return ("销售地区：ZoneCloak 没有 VPN 出口所在国家的地区代码，这台 Mac 暂时报告美国。",
                    "Sales region: ZoneCloak has no region code for your VPN location's country, so your Mac reports the United States for now.")
        case .ltDeviceRegionFallback: return ("Mac 暂时报告美国", "Your Mac reports the United States for now")

        // Saved Wi‑Fi networks: how many names an app can read, never which.
        case .envSavedWiFiNames_one:
            return ("已存储的无线局域网：App 能读到 {count} 个已存储网络的名称，网络名称可能透露你去过的地方。",
                    "Saved Wi‑Fi networks: Apps can read the name of {count} saved network. Network names can reveal where you've been.")
        case .envSavedWiFiNames_other:
            return ("已存储的无线局域网：App 能读到 {count} 个已存储网络的名称，网络名称可能透露你去过的地方。",
                    "Saved Wi‑Fi networks: Apps can read the names of {count} saved networks. Network names can reveal where you've been.")
        case .ltSavedWiFiNames_one: return ("App 能读到 {count} 个网络名称", "Apps can read {count} network name")
        case .ltSavedWiFiNames_other: return ("App 能读到 {count} 个网络名称", "Apps can read {count} network names")
        case .envSavedWiFiCountOnly:
            return ("已存储的无线局域网：App 只能看到这台 Mac 存储了多少个网络，读不到名称。",
                    "Saved Wi‑Fi networks: Apps can only see how many networks your Mac has saved, not their names.")
        case .ltSavedWiFiCountOnly: return ("App 只能看到已存储网络的数量", "Apps can only see how many")

        // Forgetting saved networks.
        case .btnForgetNetworks: return ("忘记网络…", "Forget Networks…")
        case .btnForgetSelected: return ("忘记所选网络…", "Forget Selected…")
        case .btnForget: return ("忘记", "Forget")
        case .wfTitle: return ("忘记无线局域网", "Forget Wi‑Fi Networks")
        case .wfAbout:
            return ("选择要忘记的网络。最近加入的网络没有勾选：它很可能就是正在使用的网络。",
                    "Choose the networks to forget. The one joined most recently isn't selected: it's most likely the one you're on.")
        case .wfLoading: return ("正在读取已存储的网络…", "Reading saved networks…")
        case .wfFailed: return ("助手没有列出已存储的网络。", "The helper didn't list the saved networks.")
        case .wfNone: return ("这台 Mac 没有存储无线局域网。", "Your Mac has no saved Wi‑Fi networks.")
        case .wfNetwork: return ("网络 {number}", "Network {number}")
        case .wfConfirmTitle_one: return ("要忘记 {count} 个网络吗？", "Forget {count} Network?")
        case .wfConfirmTitle_other: return ("要忘记 {count} 个网络吗？", "Forget {count} Networks?")
        case .wfConfirmText:
            return ("此操作无法撤销。使用同一 Apple 账户的 iPhone 和其他设备也会忘记这些网络（iCloud 钥匙串）。请保留正在使用的网络，否则会断开连接。",
                    "This can't be undone. Your iPhone and other devices using the same Apple Account forget them too (iCloud Keychain). Keep the network you're on, or you'll be disconnected.")
        case .msgForgotten: return ("已忘记 {count} 个网络。", "{count} networks forgotten.")
        case .msgForgottenSome:
            return ("已忘记 {count} 个网络，{failed} 个未能忘记。", "{count} networks forgotten; {failed} couldn't be forgotten.")
        default: return (key.rawValue, key.rawValue)
        }
    }
}
