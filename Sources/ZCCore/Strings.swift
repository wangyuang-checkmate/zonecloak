import Foundation

public enum Language: String, Codable, Sendable, CaseIterable {
    case zhHans
    case en

    /// Chinese when the user's first preferred language is any Chinese variant, otherwise English.
    public static func preferred(_ tags: [String]) -> Language {
        guard let first = tags.first?.lowercased() else { return .en }
        return first == "zh" || first.hasPrefix("zh-") || first.hasPrefix("zh_") ? .zhHans : .en
    }
}

/// Every user-visible string of the menu and of `zonecloak status`. Parameters are written as `{name}`.
public enum StringKey: String, CaseIterable, Sendable {
    case enabled
    case disabled
    case followingExit
    case fixedZone
    case zoneNotChosen

    case attentionZoneNotExit
    case attentionHomeNetwork
    case attentionNoLoginProtection
    case attentionIPv6Bypass
    case attentionWrongZoneRunning

    case stateNotRunning
    case stateActive
    case stateIneffective
    case stateNeedsRelaunch
    case stateWaitingQuit
    case stateRelaunching
    case statePaused
    case stateStale
    case stateUnmanaged

    case evidenceVerified
    case evidenceInjected
    case evidencePresumed
    case evidenceNative

    case morePending
    case externalInstances
    case keepWarmPaused

    case actionRestart
    case actionCancel
    case actionLaunch
    case actionRestartAll

    case menuZone
    case menuScope
    case menuHardening
    case menuDoctor
    case menuSettings
    case menuRestoreAll
    case menuQuit
    case menuPause
    case menuResume
    case menuStartAtLogin
    case noApps

    // Command-line answers.
    case cliNotManaged
    case cliNotInstalled
    case cliWrongZoneRunning
    case cliStarted
    case cliDelivered
    case cliRestarted
    case cliDidNotQuit
    case cliDidNotQuitDropped
    case cliMisdelivered
    case cliSessionHint
    case cliStartFailed
    case cliNothingToRestart
    case cliRestartingAll
    case cliNothingPending
    case cliBusy
    case cliZoneSet
    case cliZoneUnknown
    case cliRuleSet
    case cliRuleRemoved
    case cliNoSuchRule
    case cliNeedRestart
    case cliRestoreDone
    case cliRestoreConflict
    case cliRestoreFailed
    case cliStillDisguised
    case cliSystemZoneReminder
    case cliQuitting
    case cliNotRunning
    case cliNoAnswer
    case cliCannotStart
    case cliLoginItemOn
    case cliLoginItemOff
    case cliLoginItemNeedsApproval
    case cliLoginItemFailed
    case cliCannotManageSelf
    case cliCannotManageSystem
    case cliWriteFailed
    case cliStartStalled
    case cliStartedElsewhere
    case cliAbandoned
    case cliCancelled
    case cliNothingToCancel
    case cliResumed
    case cliNotPaused
    case cliRestoreSwitchedOff
    case cliInvalidRequest
    case cliShuttingDown
    case cliDoctorUnavailable

    // Dialogs of the menu-bar app.
    case confirmRestartMessage
    case confirmRestartDetail
    case buttonCopy
    case buttonOK
    case doctorRunning
    case noticeFileReset
    case noticeConfigCleaned
    case cliNotSaved
    case ruleFollow
    case ruleReal
    case enforceAuto
    case enforceAsk

    // Self-check report.
    case doctorTitle
    case doctorHost
    case doctorAboveTested
    case doctorPrivacy
    case doctorSummaryPass
    case doctorSummaryFail
    case doctorOwned
    case sipEnabled
    case sipDisabled
    case sipUnknown
    case verdictPass
    case verdictFail
    case verdictInconclusive
    case verdictSkipped
    case verdictInfo
    case checkLaunchZone
    case checkLaunchControl
    case checkWebZone
    case checkReadBack
    case checkReadBackOther
    case checkQuit
    case checkSession
    case checkBrowser
    case checkLoginItem
    case checkLocation

    // Browser hardening.
    case hardeningOff
    case hardeningSupported
    case hardeningNotControllable
    case hardeningWithheld
    case hardeningUnavailable
    case hardeningWebRTCStrict
    case hardeningWebRTCTun
    case hardeningWebRTCPartial
    case hardeningBlockLocation
    case hardeningRestart
    case firefoxPolicyTaken
    case firefoxUserPoliciesDisabled
    case firefoxPoliciesDisabled
    case policyLayerSystem
    case policyLayerManaged

    // The main window and the menus the app has while the window is open.
    case menuOpenWindow
    case appMenuHide
    case appMenuQuit
    case menuEdit
    case menuCut
    case menuCopy
    case menuPaste
    case menuSelectAll
    case menuWindow
    case menuMinimize
    case menuCloseWindow
}

public enum Strings {
    /// The text for a key, with `{name}` placeholders replaced.
    public static func text(_ key: StringKey, _ language: Language, _ parameters: [String: String] = [:]) -> String {
        var out = template(key, language)
        for (name, value) in parameters {
            out = out.replacingOccurrences(of: "{\(name)}", with: value)
        }
        return out
    }

    /// The placeholders a template uses, for the test that keeps both languages in step.
    static func parameters(of template: String) -> Set<String> {
        var names: Set<String> = []
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            names.insert(String(rest[rest.index(after: open)..<close]))
            rest = rest[rest.index(after: close)...]
        }
        return names
    }

    static func template(_ key: StringKey, _ language: Language) -> String {
        let pair = table(key)
        return language == .zhHans ? pair.zh : pair.en
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func table(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .enabled: return ("已启用", "On")
        case .disabled: return ("已停用", "Off")
        case .followingExit: return ("跟随出口", "follows the exit")
        case .fixedZone: return ("手动", "manual")
        case .zoneNotChosen: return ("尚未选择时区（跟随系统）", "no zone chosen yet (the system's)")

        case .attentionZoneNotExit: return ("时区 ≠ 出口", "zone ≠ exit")
        case .attentionHomeNetwork: return ("本地网络", "home network")
        case .attentionNoLoginProtection: return ("开机后不会自动保护", "not protected after login")
        case .attentionIPv6Bypass: return ("IPv6 绕过了 VPN", "IPv6 bypasses the VPN")
        case .attentionWrongZoneRunning: return ("有应用带着错误的时区在运行", "an app is running in the wrong zone")

        case .stateNotRunning: return ("未运行", "not running")
        case .stateActive: return ("已生效", "active")
        case .stateIneffective: return ("未生效", "not effective")
        case .stateNeedsRelaunch: return ("待重启", "needs restart")
        case .stateWaitingQuit: return ("等待退出，退出后自动重开", "waiting for you to quit it; reopens by itself")
        case .stateRelaunching: return ("正在重启", "restarting")
        case .statePaused: return ("已暂停", "paused")
        case .stateStale: return ("仍带旧时区", "still has the old zone")
        case .stateUnmanaged: return ("未管理", "not managed")

        case .evidenceVerified: return ("已验证", "verified")
        case .evidenceInjected: return ("已注入", "injected")
        case .evidencePresumed: return ("推定", "presumed")
        case .evidenceNative: return ("无需注入", "nothing to inject")

        case .morePending: return ("另有 {count} 个实例待处理", "{count} more instance(s) need a restart")
        case .externalInstances: return ("外部实例 {count} 个", "{count} external instance(s)")
        case .keepWarmPaused: return ("保温已暂停", "keep-warm paused")

        case .actionRestart: return ("重启", "Restart")
        case .actionCancel: return ("取消", "Cancel")
        case .actionLaunch: return ("以该时区启动", "Start with this zone")
        case .actionRestartAll: return ("重启全部待处理 ({count})", "Restart all that need it ({count})")

        case .menuZone: return ("时区", "Time Zone")
        case .menuScope: return ("范围", "Scope")
        case .menuHardening: return ("浏览器加固", "Browser Hardening")
        case .menuDoctor: return ("自检…", "Self-Check…")
        case .menuSettings: return ("设置…", "Settings…")
        case .menuRestoreAll: return ("全部还原", "Restore Everything")
        case .menuQuit: return ("退出", "Quit")
        case .menuPause: return ("暂停", "Pause")
        case .menuResume: return ("启用", "Resume")
        case .menuStartAtLogin: return ("登录时启动", "Start at Login")
        case .noApps: return ("还没有选择应用", "No apps selected yet")
        default: return more(key)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func more(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .cliNotManaged:
            return ("{app} 没有规则。先运行：zonecloak rule set {app}", "{app} has no rule. Run first: zonecloak rule set {app}")
        case .cliNotInstalled: return ("找不到应用 {app}", "app {app} was not found")
        case .cliWrongZoneRunning:
            return ("{app} 正以其他时区运行，没有交给它任何东西。加 --restart 让它先重启。",
                    "{app} is running in a different zone; nothing was handed to it. Add --restart to restart it first.")
        case .cliStarted: return ("已启动 {app}（{zone}）", "started {app} ({zone})")
        case .cliDelivered: return ("已交给 {app}（{zone}）", "handed to {app} ({zone})")
        case .cliRestarted: return ("已重启 {app}（{zone}）", "restarted {app} ({zone})")
        case .cliDidNotQuit:
            return ("{app} 在 {seconds} 秒内没有退出。它退出后会自动重开。",
                    "{app} did not quit within {seconds} s. It reopens by itself once it quits.")
        case .cliDidNotQuitDropped:
            return ("{app} 在 {seconds} 秒内没有退出。它退出后会自动重开；这次给的地址已丢弃。",
                    "{app} did not quit within {seconds} s. It reopens by itself once it quits; the addresses given now were dropped.")
        case .cliMisdelivered:
            return ("系统把这次打开交给了 {app} 的另一个实例：它不是 ZoneCloak 启动的，时区与 {zone} 不同。",
                    "the system handed this to another instance of {app}: one ZoneCloak did not start, running in a zone other than {zone}.")
        case .cliSessionHint:
            return ("它的窗口不会自动恢复（默认设置下如此）；可以在它的“历史记录”菜单里恢复上次的会话。",
                    "Its windows do not come back by themselves (with default settings); its History menu can restore the last session.")
        case .cliStartFailed: return ("{app} 没有启动成功", "{app} did not start")
        case .cliNothingToRestart: return ("{app} 不需要重启", "{app} does not need a restart")
        case .cliRestartingAll: return ("正在重启：{apps}", "restarting: {apps}")
        case .cliNothingPending: return ("没有待重启的应用", "no app needs a restart")
        case .cliBusy: return ("{app} 还在处理上一个请求，请稍后再试", "{app} is busy with an earlier request; try again shortly")
        case .cliZoneSet: return ("时区已设为 {zone}", "zone set to {zone}")
        case .cliZoneUnknown: return ("这台 Mac 不认识时区 {zone}", "this Mac does not know the zone {zone}")
        case .cliRuleSet: return ("规则：{app} → {mode}（{enforce}）", "rule: {app} → {mode} ({enforce})")
        case .cliRuleRemoved: return ("已移除规则：{app}", "rule removed: {app}")
        case .cliNoSuchRule: return ("{app} 没有规则", "{app} has no rule")
        case .cliNeedRestart:
            return ("{count} 个应用待重启：zonecloak relaunch --all", "{count} app(s) need a restart: zonecloak relaunch --all")
        case .cliRestoreDone: return ("已还原 {count} 处改动", "{count} change(s) undone")
        case .cliRestoreConflict: return ("未还原（之后被别人改过）：{target}", "left alone (changed by someone else since): {target}")
        case .cliRestoreFailed: return ("还原失败：{target}", "could not undo: {target}")
        case .cliStillDisguised:
            return ("仍带着伪装时区在运行，退出后恢复：{apps}", "still running with the disguised zone until they are quit: {apps}")
        case .cliSystemZoneReminder:
            return ("系统时区仍是 {zone}，原来是 {home}，请到系统设置里改回。",
                    "The system time zone is still {zone}; it was {home}. Change it back in System Settings.")
        case .cliQuitting: return ("正在退出", "quitting")
        case .cliNotRunning: return ("ZoneCloak 没有在运行", "ZoneCloak is not running")
        case .cliNoAnswer: return ("ZoneCloak 没有应答", "ZoneCloak did not answer")
        case .cliCannotStart: return ("无法启动 ZoneCloak", "ZoneCloak could not be started")
        case .cliLoginItemOn: return ("登录时启动：已开启", "start at login: on")
        case .cliLoginItemOff: return ("登录时启动：已关闭", "start at login: off")
        case .cliLoginItemNeedsApproval:
            return ("登录项已登记，但需要你在 系统设置 → 通用 → 登录项 里允许", "registered, but it needs your approval in System Settings → General → Login Items")
        case .cliLoginItemFailed: return ("登录项设置失败：{reason}", "the login item could not be changed: {reason}")
        case .cliCannotManageSelf: return ("不能给 ZoneCloak 自己设规则", "ZoneCloak cannot manage itself")
        case .cliCannotManageSystem: return ("{app} 是系统组件，不能设规则", "{app} is part of the system and cannot be managed")
        case .cliWriteFailed: return ("设置没有保存成功", "the settings could not be saved")
        case .cliStartStalled:
            return ("{app} 在 {seconds} 秒内没有启动完成，可能有系统对话框在等你回答",
                    "{app} has not finished starting after {seconds} s; a system dialog may be waiting for an answer")
        case .cliStartedElsewhere:
            return ("{app} 已被别处重新启动，这次没有交给它任何东西", "{app} was started by something else meanwhile; nothing was handed to it")
        case .cliAbandoned: return ("{app} 的重启已作废", "the restart of {app} was abandoned")
        case .cliCancelled: return ("已取消：{app} 退出后不会被重开", "cancelled: {app} will not be reopened when it quits")
        case .cliNothingToCancel: return ("{app} 没有可取消的重启", "nothing to cancel for {app}")
        case .cliResumed: return ("已恢复 {app} 的自动修复", "automatic repair is allowed again for {app}")
        case .cliNotPaused: return ("{app} 没有被暂停", "{app} is not paused")
        case .cliRestoreSwitchedOff: return ("总开关已关闭；需要时运行 zonecloak enable", "The master switch is now off; run zonecloak enable to use it again.")
        case .cliInvalidRequest: return ("请求无效：{reason}", "the request was not valid: {reason}")
        case .cliShuttingDown: return ("ZoneCloak 正在退出，请求没有执行", "ZoneCloak is quitting; the request was not carried out")
        case .cliDoctorUnavailable: return ("自检现在无法运行", "the self-check cannot run right now")
        case .confirmRestartMessage: return ("重启 {apps}？", "Restart {apps}?")
        case .confirmRestartDetail:
            return ("应用会先退出，再带着应有的时区重新打开。隐私窗口、未提交的表单、进行中的下载和通话可能丢失。",
                    "The app quits and is reopened with the zone it should have. Private windows, unsent forms, downloads and calls in progress may be lost.")
        case .buttonCopy: return ("拷贝", "Copy")
        case .buttonOK: return ("好", "OK")
        case .doctorRunning: return ("自检进行中，大约需要半分钟…", "Self-check in progress; this takes about half a minute…")
        case .noticeFileReset: return ("{file} 无法读取，已另存并重置", "{file} could not be read; it was set aside and reset")
        case .noticeConfigCleaned:
            return ("config.json 里有用不了的内容，已略去：{entries}（原文件另存在旁边）",
                    "config.json held entries that cannot be used; they were left out: {entries} (the file as it was is kept next to it)")
        case .cliNotSaved:
            return ("没能保存，{app} 没有被重启", "{app} was not restarted: its restart could not be saved first")
        case .ruleFollow: return ("跟随", "follow")
        case .ruleReal: return ("保持真实时区", "real zone")
        case .enforceAuto: return ("自动修复", "auto")
        case .enforceAsk: return ("只提示", "ask")

        case .doctorTitle: return ("ZoneCloak {version} 自检报告", "ZoneCloak {version} self-check")
        case .doctorHost: return ("macOS {os} ({build}) · {arch} · SIP {sip}", "macOS {os} ({build}) · {arch} · SIP {sip}")
        case .doctorAboveTested:
            return ("此系统版本高于 CI 实测过的最高版本 {tested}：下面是这个版本上仅有的实测结果。",
                    "This OS version is above {tested}, the highest one CI has tested: the results below are the only measurements for it.")
        case .doctorPrivacy:
            return ("本报告不含 IP、用户名和路径；时区只写成 target（目标）/ real（真实）/ other（其他）。",
                    "This report contains no IP address, user name or path; zones appear only as target / real / other.")
        case .doctorSummaryPass: return ("结论：核心机制在这台 Mac 上有效。", "Result: the core mechanism works on this Mac.")
        case .doctorSummaryFail: return ("结论：有检查没有通过，见上。", "Result: some checks did not pass, see above.")
        case .doctorOwned: return ("本工具当前写入的外部设置：{targets}", "External settings currently written by this tool: {targets}")
        case .sipEnabled: return ("开启", "on")
        case .sipDisabled: return ("关闭", "off")
        case .sipUnknown: return ("未知", "unknown")
        case .verdictPass: return ("通过", "PASS")
        case .verdictFail: return ("失败", "FAIL")
        case .verdictInconclusive: return ("无法判定", "INCONCLUSIVE")
        case .verdictSkipped: return ("跳过", "SKIPPED")
        case .verdictInfo: return ("信息", "INFO")
        case .checkLaunchZone: return ("带时区启动：libc 与 Foundation 读到目标时区", "zone given at launch reaches libc and Foundation")
        case .checkLaunchControl: return ("对照：不带时区启动时读到真实时区", "control: without a zone the real zone is read")
        case .checkWebZone: return ("网页进程（WKWebView）跟随启动时区", "web content process (WKWebView) follows the zone given at launch")
        case .checkReadBack: return ("能读回本工具所启动进程的环境", "the environment of a process the tool started can be read back")
        case .checkReadBackOther: return ("能读回其他应用（访达）的环境", "the environment of another app (Finder) can be read back")
        case .checkQuit: return ("优雅退出：请求被接受，进程随后退出", "graceful quit: accepted, and the process exits")
        case .checkSession: return ("会话变量：被继承、显式值优先、可撤销", "session variables: inherited, an explicit value wins, revocable")
        case .checkBrowser: return ("{subject}：验证页的每个通道都是目标时区", "{subject}: every channel of the verify page shows the target zone")
        case .checkLoginItem: return ("登录项", "login item")
        case .checkLocation: return ("安装位置", "install location")
        default: return hardening(key)
        }
    }

    private static func hardening(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .hardeningOff: return ("未开启", "off")
        case .hardeningSupported: return ("支持", "supported")
        case .hardeningNotControllable: return ("WebRTC 不可控", "WebRTC cannot be controlled here")
        case .hardeningWithheld: return ("未提供（测试未通过）", "not offered (it did not pass testing)")
        case .hardeningUnavailable: return ("此 Mac 上不可用：{reason}", "not available on this Mac: {reason}")
        case .hardeningWebRTCStrict: return ("WebRTC 严格", "WebRTC strict")
        case .hardeningWebRTCTun: return ("WebRTC（TUN / 系统级 VPN）", "WebRTC (TUN / system VPN)")
        case .hardeningWebRTCPartial: return ("WebRTC（仅部分键）", "WebRTC (some keys only)")
        case .hardeningBlockLocation: return ("阻断定位", "location block")
        case .hardeningRestart: return ("重启后生效：{apps}", "takes effect after a restart: {apps}")
        case .firefoxPolicyTaken:
            return ("{layer}已有 {policy} 策略，用户级的同名策略会被整条丢弃",
                    "the {layer} level already has a {policy} policy, so Firefox would discard the user-level one as a whole")
        case .firefoxUserPoliciesDisabled:
            return ("{layer}设置了 DisableMacOSUserPolicies", "DisableMacOSUserPolicies is set at the {layer} level")
        case .firefoxPoliciesDisabled:
            return ("系统级的 EnterprisePoliciesEnabled 不是 true", "EnterprisePoliciesEnabled at the system level is not true")
        case .policyLayerSystem: return ("系统级", "system")
        case .policyLayerManaged: return ("受管级", "managed")
        default: return window(key)
        }
    }

    private static func window(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .menuOpenWindow: return ("打开 ZoneCloak…", "Open ZoneCloak…")
        case .appMenuHide: return ("隐藏 ZoneCloak", "Hide ZoneCloak")
        case .appMenuQuit: return ("退出 ZoneCloak", "Quit ZoneCloak")
        case .menuEdit: return ("编辑", "Edit")
        case .menuCut: return ("剪切", "Cut")
        case .menuCopy: return ("拷贝", "Copy")
        case .menuPaste: return ("粘贴", "Paste")
        case .menuSelectAll: return ("全选", "Select All")
        case .menuWindow: return ("窗口", "Window")
        case .menuMinimize: return ("最小化", "Minimize")
        case .menuCloseWindow: return ("关闭窗口", "Close Window")
        default: return (key.rawValue, key.rawValue)
        }
    }
}
