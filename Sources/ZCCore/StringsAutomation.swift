import Foundation

// The texts of what the tool now does by itself (0.4.0). One more table of `Strings`, in a file of its own: the keys are
// in `StringKey`, and the test that keeps both languages in step covers them like every other.
//
// The notifications say what happened, why (in the window's own words for the reason) and the one
// step there is. None of them names a zone, a city, a node or an address: they are shown on the
// lock screen and kept in Notification Centre. The only things filled in are app names, a count,
// a version number, and texts of this table and the window's.

extension Strings {
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func automation(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .ntfFrozenStep: return ("{reason}建议：{step}。", "{reason} Suggested fix: {step}.")
        case .ntfFrozenNoStep: return ("{reason}打开 ZoneCloak 查看详情。", "{reason} Open ZoneCloak for details.")
        case .ntfFrozenByAgentBody:
            return ("助手无响应，受保护的 App 已暂停。打开 ZoneCloak 查看处理方法。",
                    "ZoneCloak Helper isn't responding, so your protected apps are paused. Open ZoneCloak to see what to do.")
        case .ntfRunningTitle: return ("受保护的 App 已恢复运行", "Apps Resumed")
        case .ntfRunningBody: return ("VPN 出口已重新确认，App 已从暂停处恢复运行。", "Your VPN location is verified again, and apps resume where they left off.")
        case .ntfRestartedTitle: return ("已重新打开 {apps}", "Restarted {apps}")
        case .ntfRestartedBody: return ("系统时区已更改，App 重新打开后才会使用新时区。", "Your time zone changed, and apps pick it up only when they open.")
        case .ntfAwaitRestartTitle: return ("需重新打开 {apps}", "Restart {apps}")
        case .ntfAwaitRestartBody: return ("仍在使用旧时区。请在 ZoneCloak 中点按“重新打开”。", "The old time zone is still in use. Click Restart in ZoneCloak.")
        case .ntfUpdatedTitle: return ("ZoneCloak 已更新到 {version}", "ZoneCloak Updated to {version}")
        case .ntfUpdatedTitleNoVersion: return ("ZoneCloak 已更新", "ZoneCloak Updated")
        case .ntfUpdatedBody: return ("无需任何操作。", "No action needed.")
        case .ntfUpdateFailedTitle: return ("ZoneCloak 未能自动更新", "ZoneCloak Couldn't Update")
        case .ntfUpdateFailedBody: return ("当前版本仍在运行。打开 ZoneCloak 的“设置”查看详情。", "Your current version is still running. Open ZoneCloak Settings for details.")
        case .ntfAndMore: return ("{names} 及另外 {more} 个 App", "{names} and {more} more")
        // 0.4.4: the answer to Check Now. The reason is one of the window's own short reasons.
        case .ntfManualVerified: return ("VPN 出口已确认，系统时区与出口一致。", "Your VPN location is verified, and the system time zone matches it.")
        case .ntfManualNotVerified: return ("未能确认 VPN 出口：{reason}", "Couldn't verify your VPN location: {reason}")

        case .autoNotifyToggle: return ("发送通知", "Notifications")
        case .autoRestartToggle: return ("时区变化后自动重新打开 App", "Restart apps automatically after the time zone changes")
        case .appsSuggestAbout:
            return ("已为你勾选这台 Mac 上的浏览器、聊天和 AI App，取消不需要的即可。",
                    "We found these browsers, chat apps and AI apps on your Mac. Deselect any you don't want to protect.")
        case .appsSuggestBrowser: return ("浏览器", "Browser")
        case .appsSuggestChat: return ("聊天", "Chat")
        case .appsSuggestAssistant: return ("AI App", "AI app")
        case .appsPickToggle: return ("选择", "Select")
        case .btnAddOne: return ("添加", "Add")
        case .appsPickNone: return ("请至少勾选一个 App。", "Select at least one app.")
        case .appsPickTooMany: return ("最多可勾选 {count} 个 App。", "You can select up to {count} apps.")
        case .msgWorking: return ("正在处理…", "Working…")

        // What used to say "needs an administrator" for something the helper now carries out
        // without a password (the 0.3 texts stay in their table, unused by the window).
        case .hlOffTextFree: return ("VPN 断开时，App 不会被暂停。", "Your apps keep running even if the VPN drops.")
        case .zoneResumesBySelf: return ("VPN 出口变化过于频繁，稍后将自动恢复跟随。", "Your VPN location changed too often. Following resumes automatically.")
        default: return design(key)
        }
    }
}
