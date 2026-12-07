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

        case .autoTitle: return ("自动处理", "Done for you")
        case .autoNotifyToggle: return ("通知", "Notifications")
        case .autoNotifyOnDetail:
            return ("应用被冻结、恢复运行、需要重启或已自动重启，以及更新结果，都会通知你。窗口开着时不通知。",
                    "You are told when the apps are frozen, run again, need a restart or were restarted, and how an update went. Not while this window is in front.")
        case .autoNotifyOffDetail:
            return ("已关闭：应用被冻结时不会提醒你，只有打开窗口或看菜单栏图标才知道。",
                    "Off: nothing tells you when the apps are frozen; only this window and the menu bar icon show it.")
        case .autoRestartToggle: return ("时区变化后自动重启需要的应用", "Restart apps that need it after the time zone changes")
        case .autoRestartOnDetail:
            return ("有些应用只在启动时读一次时区。时区变了以后，ZoneCloak 会在它们不在前台时让它们正常退出并重新打开（不会强制结束；有未保存的内容时不会动它）。正在使用的应用会显示“待重启”。",
                    "Some apps read the time zone only once, when they start. After it changes, ZoneCloak quits them normally and opens them again while they are not in front (never by force, and not while one shows unsaved work). An app you are using is shown as needing a restart.")
        case .autoRestartOffDetail:
            return ("已关闭：需要重启的应用会显示“待重启”，由你来点。", "Off: apps that need a restart are shown as such, and you restart them.")

        case .appsSuggestTitle: return ("建议保护这些应用", "Suggested apps to protect")
        case .appsSuggestAbout:
            return ("这是这台 Mac 上已安装的浏览器、聊天和 AI 应用，已经替你勾好。不想保护的取消勾选，然后点一下按钮即可。",
                    "These are the browsers, chat and AI apps installed on this Mac, ticked for you. Untick what you do not want, then click the button once.")
        case .appsSuggestBrowser: return ("浏览器", "browser")
        case .appsSuggestChat: return ("聊天", "chat")
        case .appsSuggestAssistant: return ("AI 应用", "AI app")
        case .appsPickToggle: return ("选中", "Select")
        case .btnProtectPicked: return ("保护这 {count} 个应用", "Protect these {count} apps")
        case .btnAddPicked: return ("添加 {count} 个应用", "Add {count} apps")
        case .btnAddOne: return ("添加", "Add")
        case .appsPickNone: return ("先勾选要添加的应用。", "Tick the apps to add first.")
        case .appsPickTooMany:
            return ("勾选的太多了：列表最多 {count} 个应用。请取消几个。", "Too many are ticked: the list takes {count} apps at most. Untick a few.")
        case .msgWorking: return ("正在处理…", "Working…")

        // What used to say "needs an administrator" for something the helper now carries out
        // without a password (the 0.3 texts stay in their table, unused by the window).
        case .appsSubFreeAdds:
            return ("只要 VPN 出口没有核实，ZoneCloak 就冻结这些应用。添加应用不用输密码；移除应用或放宽它的设置需要管理员批准。",
                    "The apps ZoneCloak freezes whenever the VPN exit is not verified. Adding an app needs no password; removing one or loosening its setting needs an administrator's approval.")
        case .hlOffTextFree:
            return ("无论 VPN 状态如何，受保护的应用都不会被冻结。重新开启保护不用输密码。",
                    "The protected apps are not frozen, whatever the VPN does. Switching protection on needs no password.")
        case .protectionOffDetailFree:
            return ("已关闭：无论 VPN 状态如何都不冻结任何应用，时区保持原样。开启不用输密码。",
                    "Off: nothing is frozen, whatever the VPN does, and the time zone is left as it is. Switching it on needs no password.")
        case .zoneResumesBySelf:
            return ("ZoneCloak 会在停止一小时后自己恢复跟随（短时间内反复停止时等得更久，最长 8 小时）。点“重新跟随”可以马上恢复，那需要管理员密码。",
                    "ZoneCloak follows the exit again by itself an hour after it stopped (longer when it keeps stopping, eight hours at most). Follow Again does it at once, and needs an administrator's password.")
        default: return (key.rawValue, key.rawValue)
        }
    }
}
