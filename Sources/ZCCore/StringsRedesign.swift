import Foundation

// The texts of the 0.4.3 window and menu (the System Settings-style redesign). One more table of
// `Strings`; the test that keeps both languages in step covers it like every other.
//
// The copy follows the redesign's rules: English in Title Case for titles and buttons, sentence
// case for rows and lines, contractions, " · " as the one separator, an ellipsis only where more
// input follows; Chinese with full-width punctuation, a space between Chinese and Latin text or
// digits, "App" for an app, "项" to count issues. None of them names a zone, a city or a node.

extension Strings {
    /// The text for a count: the `_one` key for 1, the `_other` key for any other number, with
    /// `{count}` filled in. Chinese has one form; both keys carry it.
    public static func count(_ one: StringKey, _ other: StringKey, _ count: Int, _ language: Language,
                             _ parameters: [String: String] = [:]) -> String {
        text(count == 1 ? one : other, language, parameters.merging(["count": String(count)]) { _, new in new })
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func redesign(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .issueCount_one: return ("{count} 项待处理", "{count} Issue")
        case .issueCount_other: return ("{count} 项待处理", "{count} Issues")
        case .menuMoreIssues_one: return ("还有 {count} 项待处理…", "{count} More Issue…")
        case .menuMoreIssues_other: return ("还有 {count} 项待处理…", "{count} More Issues…")
        case .menuTurnOn: return ("打开保护", "Turn On Protection")
        case .connectionTitle: return ("连接", "Connection")
        case .detailsTitle: return ("详细信息", "Details")
        case .ovZoneLabel: return ("时区", "Time zone")
        case .ovZoneFollows: return ("跟随 VPN 出口", "Follows VPN location")
        case .ovZoneManual: return ("手动：{city}", "Manual: {city}")
        case .ovZoneStopped: return ("已停止跟随", "Stopped following")
        case .ovZoneIDLabel: return ("时区 ID", "Time zone ID")
        case .fixesSummary: return ("已启用 {done} 项（共 {total} 项）", "{done} of {total} applied")
        case .hlChooseAppsTitle: return ("选择要保护的 App", "Choose Apps to Protect")
        case .hlHelperSilentSub: return ("助手无响应，时区不会跟随出口。", "The helper isn't responding, so your time zone won't follow the VPN.")
        case .installCardText:
            return ("粘贴到终端中运行，无需 sudo。安装器会询问一次密码。", "Paste it into Terminal without sudo. The installer asks for your password once.")
        case .installCardTextNoCommand:
            return ("此版本没有安装命令。请运行随此版本发布的 install.sh，或安装正式版本。",
                    "This build has no install command. Run the install.sh published with it, or install a release.")
        case .migBanner: return ("ZoneCloak 0.3 更改了 App 的保护方式。", "ZoneCloak 0.3 changed how apps are protected.")
        case .btnReview: return ("查看…", "Review…")
        case .btnDone: return ("完成", "Done")
        case .whyHelperSilent: return ("允许之前，ZoneCloak 的助手无法运行。", "ZoneCloak's helper can't run until it's allowed.")
        case .whyAgentLogin: return ("登录后 ZoneCloak 不会运行，App 将保持暂停。", "ZoneCloak won't run after you log in, so your apps stay paused.")
        case .whyJobNotRunning: return ("ZoneCloak 的后台项目未运行。", "ZoneCloak's background item isn't running.")
        case .whyAnotherNode: return ("无法通过当前节点确定 VPN 出口的位置。", "Your VPN location couldn't be found through this node.")
        case .whyNotTaken: return ("助手两次未接受 VPN 出口。", "The helper didn't accept your VPN location, twice.")
        case .whyZoneGuard: return ("有程序反复改回系统时区。", "Something keeps setting your time zone back.")
        case .adYourClientInText: return ("VPN 客户端", "your VPN client")
        case .whyDaemonConnect: return ("流量未经过 {client}。", "Your traffic isn't going through {client}.")
        default: return (key.rawValue, key.rawValue)
        }
    }
}
