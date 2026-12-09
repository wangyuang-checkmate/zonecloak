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
        case .ntfFrozenStep: return ("{reason}可以做的：{step}。", "{reason} What you can do: {step}.")
        case .ntfFrozenNoStep: return ("{reason}打开 ZoneCloak 窗口查看详情。", "{reason} Open the ZoneCloak window for details.")
        case .ntfFrozenByAgentBody:
            return ("系统助手没有应答，ZoneCloak 先把它们暂停了。打开 ZoneCloak 窗口查看怎么办。",
                    "The system helper does not answer, so ZoneCloak paused them itself. Open the ZoneCloak window to see what to do.")
        case .ntfRunningTitle: return ("受保护的应用已恢复运行", "The protected apps are running again")
        case .ntfRunningBody: return ("一切正常，它们从暂停的地方继续。", "Everything is in order; they go on where they were paused.")
        case .ntfRestartedTitle: return ("已自动重启 {apps}", "Restarted {apps}")
        case .ntfRestartedBody:
            return ("系统时区变了，这些应用要重启才会使用新的时区。", "The system time zone changed, and these apps use the new one only after a restart.")
        case .ntfAwaitRestartTitle: return ("{apps} 需要重启", "{apps} should be restarted")
        case .ntfAwaitRestartBody:
            return ("它们还在用启动时的时区。在 ZoneCloak 窗口里点“重启”，或者自己退出后再打开。",
                    "They still use the time zone they started with. Click Restart in the ZoneCloak window, or quit and open them yourself.")
        case .ntfUpdatedTitle: return ("ZoneCloak 已更新到 {version}", "ZoneCloak was updated to {version}")
        case .ntfUpdatedTitleNoVersion: return ("ZoneCloak 已更新", "ZoneCloak was updated")
        case .ntfUpdatedBody: return ("不需要你做任何事。", "There is nothing you need to do.")
        case .ntfUpdateFailedTitle: return ("ZoneCloak 没能自动更新", "ZoneCloak could not update itself")
        case .ntfUpdateFailedBody:
            return ("现在用的仍是原来的版本。打开 ZoneCloak 窗口的“设置”查看。",
                    "The version you had is still in use. Open Settings in the ZoneCloak window to see more.")
        case .ntfAndMore: return ("{names} 及另外 {more} 个应用", "{names} and {more} more")

        case .autoNotifyToggle: return ("通知", "Notifications")
        case .autoRestartToggle: return ("时区变化后重新打开 App", "Restart apps after the time zone changes")
        case .appsSuggestAbout:
            return ("已为你勾选这台 Mac 上的浏览器、聊天和 AI App，取消不需要的即可。",
                    "We found these browsers, chat apps and AI apps on your Mac. Deselect any you don't want to protect.")
        case .appsSuggestBrowser: return ("浏览器", "Browser")
        case .appsSuggestChat: return ("聊天", "Chat")
        case .appsSuggestAssistant: return ("AI App", "AI app")
        case .appsPickToggle: return ("选择", "Select")
        case .btnAddOne: return ("添加", "Add")
        case .appsPickNone: return ("请先勾选要添加的 App。", "Select the apps to add first.")
        case .appsPickTooMany: return ("勾选的 App 太多，列表最多 {count} 个。请取消几个。", "Too many apps are selected. The list holds {count} at most.")
        case .msgWorking: return ("正在处理…", "Working…")

        // What used to say "needs an administrator" for something the helper now carries out
        // without a password (the 0.3 texts stay in their table, unused by the window).
        case .hlOffTextFree: return ("VPN 断开时，App 不会被暂停。", "Your apps keep running even if the VPN drops.")
        case .zoneResumesBySelf: return ("VPN 出口变化太频繁，稍后会自动恢复跟随。", "Your VPN location changed too often. Following resumes automatically.")
        default: return design(key)
        }
    }
}
