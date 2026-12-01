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

    case wNavOverview
    case wNavApps
    case wNavZone
    case wNavCheck
    case wNavSettings
    case wSwitchOn
    case wSwitchOff
    case wSwitchOnDetail
    case wSwitchOffDetail
    case wTargetZone
    case wThisMac
    case wZoneNotChosen
    case wChange
    case wChoose
    case wAttention
    case wAskReopenTitle
    case wAskReopenText
    case wReopen
    case wLeaveClosed
    case wNeedsRestartTitle
    case wNeedsRestartText
    case wStaleText
    case wPausedTitle
    case wPausedText
    case wResume
    case wWaitingTitle
    case wWaitingText
    case wIneffectiveTitle
    case wIneffectiveText
    case wOpenCheck
    case wNoLoginTitle
    case wNoLoginText
    case wTurnOnLogin
    case wLoginApprovalTitle
    case wLoginApprovalText
    case wOpenLoginSettings
    case wSteps
    case wStepZone
    case wStepApps
    case wStepLogin
    case wStepCheck
    case wDone
    case wTodo
    case wAddApps
    case wManaged
    case wManageApps
    case wNotInApplications
    case wAppsSub
    case wNoRules
    case wModeTitle
    case wModeFollow
    case wModeReal
    case wModeFixed
    case wModeOther
    case wEnforceTitle
    case wEnforceAsk
    case wEnforceAuto
    case wAutoNeedsProof
    case wAutoDemoted
    case wAwaitingStatus
    case wRemove
    case wAdd
    case wAddSection
    case wAppSearch
    case wOtherApp
    case wNoAppMatch
    case wMoreApps
    case wRuleFootnote
    case wRunning
    case wZoneSub
    case wZonePickingFor
    case wZoneSearch
    case wZoneCommon
    case wZoneResults
    case wNoZoneMatch
    case wCurrent
    case wCheckSub
    case wCheckAbout
    case wCheckBrowsers
    case wCheckBrowsersDetail
    case wCheckSession
    case wCheckSessionDetail
    case wCheckRun
    case wCheckRunning
    case wCheckResult
    case wCheckPassed
    case wCheckFailed
    case wCheckAboveTested
    case wCheckUnavailable
    case wCopyReport
    case wReportCopied
    case wReport
    case wSettingsStart
    case wLoginToggle
    case wLoginOnDetail
    case wLoginOffDetail
    case wRestoreSection
    case wRestoreText
    case wRestoreButton
    case wAbout
    case wVersion
    case wUpdateText
    case wOpenReleases
    case wQuitButton
    case wConfirmRestoreTitle
    case wConfirmRestoreText
    case wConfirmRestoreButton
    case wConfirmQuitTitle
    case wConfirmQuitText
    case wPendingRestart
    case wRestoreSwitchedOff
    case wWrongZoneRunning
    case wNotManaged
    case wKeptClosed
    case stateAwaitingAnswer
    case wStaleOffText
    case wAppsProtectionOff
    case wSwitchOnButton
    case wEvidenceVerified
    case wEvidenceInjected
    case wEvidencePresumed
    case wEvidenceNative
    case wExternalText
    case wQuitting
    case wRuleSet
    case wCannotHaveRule
    case envVerdictGood
    case envVerdictInfo
    case envVerdictAttention
    case envVerdictProblem
    case envReportTitle
    case envReportPrivacy
    case envVPNTunnel
    case envVPNProxyNotListening
    case envVPNOffline
    case envVPNNone
    case envVPNUnknown
    case envVPNProxyOnly
    case envVPNProxyRemote
    case envVPNAutomaticProxy
    case envAdviceUseTUN
    case envAdviceProxyNotListening
    case envIPv6None
    case envIPv6Tunnel
    case envIPv6Physical
    case envIPv6Unknown
    case envAdviceIPv6LinkLocal
    case envAdviceIPv6Tunnel
    case envAdviceIPv6OnlyNetwork
    case envIPv6AddressPresent
    case envIPv6AddressAbsent
    case envDNSPhysical
    case envDNSUnknown
    case envDNSBound
    case envDNSLocal
    case envDNSNoRoute
    case envDNSFakeIP
    case envDNSTunnel
    case envAdviceDNS
    case envAdviceDNSLocal
    case envZoneIsTarget
    case envZoneNotTarget
    case envZoneNoTarget
    case envZoneLinkUnusual
    case envAdviceSetSystemZone
    case envAdviceChooseZone
    case envCityNone
    case envCityOther
    case envCityUnreadable
    case envCitySame
    case envAdviceCity
    case envAdviceCityUnreadable
    case envLocationOn
    case envLocationOff
    case envLocationUnknown
    case envAdviceLocation
    case envAutomaticZoneMoot
    case envAutomaticZoneOn
    case envAutomaticZoneOff
    case envAutomaticZoneOldRecord
    case envAutomaticZoneUnknown
    case envAdviceAutomaticZone
    case envComputerNamePersonal
    case envComputerNameGeneric
    case envComputerNameUnknown
    case envAdviceComputerName
    case envSIPOn
    case envSIPOff
    case envSIPUnknown
    case wEnvSection
    case wEnvAbout
    case wEnvRun
    case wEnvRunning
    case wEnvNothingFound
    case wEnvFound
    case wEnvUnavailable
    case wLimitsBanner
    case wLimitsCheck
    case cliEnvironmentUnavailable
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
        default: return pages(key)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func pages(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .wNavOverview: return ("概览", "Overview")
        case .wNavApps: return ("应用", "Apps")
        case .wNavZone: return ("时区", "Time Zone")
        case .wNavCheck: return ("自检", "Self-check")
        case .wNavSettings: return ("设置", "Settings")
        case .wSwitchOn: return ("保护已开启", "Protection is on")
        case .wSwitchOff: return ("保护已关闭", "Protection is off")
        case .wSwitchOnDetail:
            return ("受管应用由 ZoneCloak 启动或重启时带着它的时区。从别处（程序坞、链接）启动的先以真实时区运行；那不是它该用的时区时，这里会把它列为待重启，规则设为“自动重启一次”的则被重启一次。",
                    "A managed app gets its zone when ZoneCloak starts or restarts it. Started elsewhere (the Dock, a link) it first runs in the real zone; where that is not its zone it is listed here as needing a restart, or is restarted once if its rule says so.")
        case .wSwitchOffDetail: return ("关闭期间不启动也不重启任何应用；已在运行的应用保持原样。", "While it is off nothing is started or restarted; apps that are running stay as they are.")
        case .wTargetZone: return ("目标时区", "Target zone")
        case .wThisMac: return ("本机时区", "This Mac's zone")
        case .wZoneNotChosen: return ("尚未选择（暂用本机时区）", "Not chosen yet (this Mac's zone is used)")
        case .wChange: return ("更改…", "Change…")
        case .wChoose: return ("选择…", "Choose…")
        case .wAttention: return ("需要处理", "Needs attention")
        case .wAskReopenTitle: return ("ZoneCloak 退出了 {app}，还没有重开", "ZoneCloak quit {app} and has not reopened it")
        case .wAskReopenText: return ("可能是 ZoneCloak 当时被中断了，也可能是重开没有成功。要现在带着它的时区重开吗？", "ZoneCloak may have been interrupted, or reopening the app did not work. Reopen it now with its zone?")
        case .wReopen: return ("重开", "Reopen")
        case .wLeaveClosed: return ("不用了", "Leave It Closed")
        case .wNeedsRestartTitle: return ("{app} 待重启", "{app} needs a restart")
        case .wNeedsRestartText: return ("它正在运行，但带着的不是它该用的时区。重启一次即可。", "It is running, but not with the zone it should have. One restart puts that right.")
        case .wStaleText: return ("它不再受管，却还带着之前的时区在运行。重启一次即可恢复。", "It is no longer managed, yet still runs with the earlier zone. One restart puts that right.")
        case .wPausedTitle: return ("{app} 的自动重启已暂停", "Automatic restarts of {app} are paused")
        case .wPausedText: return ("它在短时间内被自动重启了好几次，ZoneCloak 不再自动处理它。", "It was restarted automatically several times in a short while, and ZoneCloak has stopped doing so.")
        case .wResume: return ("恢复自动重启", "Resume")
        case .wWaitingTitle: return ("正在等 {app} 退出", "Waiting for {app} to quit")
        case .wWaitingText: return ("已经请它退出，它还没有退出。你手动退出后，ZoneCloak 会带着它的时区重开它。", "It was asked to quit and has not. Quit it yourself, and ZoneCloak reopens it with its zone.")
        case .wIneffectiveTitle: return ("时区没有在 {app} 里生效", "The zone has no effect in {app}")
        case .wIneffectiveText: return ("它是带着目标时区启动的，但检查显示它用的仍是别的时区。运行自检可以看出这台 Mac 上哪一步不成立。", "It was started with the target zone, yet a check shows it using another one. The self-check tells which step fails on this Mac.")
        case .wOpenCheck: return ("打开自检", "Open Self-check")
        case .wNoLoginTitle: return ("开机后不会自动保护", "No protection after this Mac restarts")
        case .wNoLoginText: return ("ZoneCloak 没有设为登录时启动。重启电脑后，在你打开它之前启动的应用用的都是真实时区。", "ZoneCloak is not set to start at login. After a restart, apps opened before you open ZoneCloak run in the real zone.")
        case .wTurnOnLogin: return ("开启登录时启动", "Start at Login")
        case .wLoginApprovalTitle: return ("登录项还需要批准", "The login item still needs approval")
        case .wLoginApprovalText: return ("ZoneCloak 已登记为登录项，但要在“系统设置 > 通用 > 登录项”里允许之后才会生效。", "ZoneCloak is registered as a login item, but that takes effect only once it is allowed in System Settings > General > Login Items.")
        case .wOpenLoginSettings: return ("打开系统设置", "Open System Settings")
        case .wSteps: return ("开始使用", "Getting started")
        case .wStepZone: return ("选择目标时区", "Choose the target zone")
        case .wStepApps: return ("添加要管理的应用", "Add the apps to manage")
        case .wStepLogin: return ("设为登录时启动", "Have ZoneCloak start at login")
        case .wStepCheck: return ("运行一次自检", "Run the self-check once")
        case .wDone: return ("已完成", "Done")
        case .wTodo: return ("待办", "To do")
        case .wAddApps: return ("添加应用…", "Add Apps…")
        case .wManaged: return ("受管的应用", "Managed apps")
        case .wManageApps: return ("管理应用…", "Manage Apps…")
        case .wNotInApplications: return ("ZoneCloak 没有在“应用程序”文件夹里运行，登录时启动和自检可能不可靠。请用发布页上的安装命令安装一次。", "ZoneCloak is not running from the Applications folder; starting at login and the self-check may be unreliable. Install it once with the command on the releases page.")
        case .wAppsSub:
            return ("选择要管理的应用和各自的时区。应用由 ZoneCloak 启动或重启时带着它的时区；从别处（程序坞、链接）启动的先以真实时区运行，之后怎么办由“在 ZoneCloak 之外启动时”决定。",
                    "Choose the apps to manage and the zone of each. An app gets its zone when ZoneCloak starts or restarts it; started elsewhere (the Dock, a link) it first runs in the real zone, and “When started outside ZoneCloak” says what happens then.")
        case .wNoRules: return ("还没有受管的应用。在下面添加浏览器或其他应用。", "No managed apps yet. Add a browser or another app below.")
        case .wModeTitle: return ("时区", "Zone")
        case .wModeFollow: return ("跟随目标时区（{zone}）", "Follow the target zone ({zone})")
        case .wModeReal: return ("保持真实时区（{zone}）", "Keep the real zone ({zone})")
        case .wModeFixed: return ("固定：{zone}", "Always {zone}")
        case .wModeOther: return ("固定为其他时区…", "Always another zone…")
        case .wEnforceTitle: return ("在 ZoneCloak 之外启动时", "When started outside ZoneCloak")
        case .wEnforceAsk: return ("只提示", "Only say so")
        case .wEnforceAuto: return ("自动重启一次", "Restart it once")
        case .wAutoNeedsProof: return ("这台 Mac 的系统比测试过的新，自动重启暂时按“只提示”执行。等你用 ZoneCloak 里的“重启”按钮重启它一次、过程正常之后才会生效。", "This Mac's system is newer than what was tested, so for now this works like “only say so”. It becomes automatic once a restart of the app with the Restart button in ZoneCloak has gone through without trouble.")
        case .wAutoDemoted: return ("上次请它退出没有成功，自动重启已降为“只提示”。用 ZoneCloak 里的“重启”按钮成功重启它一次后恢复。", "Asking it to quit did not work last time, so this now works like “only say so”. One successful restart with the Restart button in ZoneCloak turns it back on.")
        case .wAwaitingStatus: return ("已被 ZoneCloak 退出，尚未重开", "quit by ZoneCloak, not reopened yet")
        case .wRemove: return ("移除", "Remove")
        case .wAdd: return ("添加", "Add")
        case .wAddSection: return ("添加应用", "Add an app")
        case .wAppSearch: return ("搜索已安装的应用", "Search installed apps")
        case .wOtherApp: return ("其他…", "Other…")
        case .wNoAppMatch: return ("没有匹配的应用。点“其他…”可以从磁盘上选。", "No app matches. “Other…” lets you pick one from disk.")
        case .wMoreApps: return ("还有 {count} 个，输入名字查找。", "{count} more; type a name to find them.")
        case .wRuleFootnote:
            return ("规则在 ZoneCloak 下一次启动或重启该应用时生效。在那之前，已在运行的应用保持它现有的时区，从别处（程序坞、链接）启动的用的是真实时区。",
                    "A rule applies when ZoneCloak next starts or restarts the app. Until then an app that is already running keeps the zone it has, and one started elsewhere (the Dock, a link) runs in the real zone.")
        case .wRunning: return ("正在运行", "running")
        case .wZoneSub: return ("设为“跟随目标时区”的应用，由 ZoneCloak 启动或重启时用的就是这个时区。", "Apps set to follow the target zone get this zone when ZoneCloak starts or restarts them.")
        case .wZonePickingFor: return ("正在为 {app} 选择固定时区。选中后只影响这个应用。", "Choosing the zone {app} always uses. It affects this app only.")
        case .wZoneSearch: return ("按城市或时区名搜索，如 东京、Tokyo、Asia/Tokyo", "Search by city or zone name, such as Tokyo or Asia/Tokyo")
        case .wZoneCommon: return ("常用", "Common")
        case .wZoneResults: return ("搜索结果", "Results")
        case .wNoZoneMatch: return ("没有找到“{query}”。试试城市的英文名，或 Asia/Tokyo 这样的时区名。", "Nothing found for “{query}”. Try the English name of a city, or a zone name such as Asia/Tokyo.")
        case .wCurrent: return ("当前", "Current")
        case .wCheckSub: return ("检查时区在这台 Mac 上是否真的生效。", "Checks whether the zone really takes effect on this Mac.")
        case .wCheckAbout: return ("自检会把 ZoneCloak 自带的小程序实际启动几次，看它读到的时区对不对。它不会退出或重启你的应用。", "The self-check starts ZoneCloak's own small helper a few times and looks at the zone it reads. It never quits or restarts your apps.")
        case .wCheckBrowsers: return ("同时检查已安装的浏览器", "Also check the installed browsers")
        case .wCheckBrowsersDetail: return ("Chrome、Edge、Firefox 各用一个临时配置打开几秒；Safari 只在它没有运行时检查。", "Chrome, Edge and Firefox are each opened for a few seconds with a throw-away profile; Safari only when it is not running.")
        case .wCheckSession: return ("同时检查会话变量", "Also check session-wide variables")
        case .wCheckSessionDetail: return ("会把一个测试时区写进登录会话几秒钟，随后撤销。", "Puts a test zone into the login session for a few seconds, then takes it back.")
        case .wCheckRun: return ("运行自检", "Run the Self-check")
        case .wCheckRunning: return ("正在检查，可能需要一两分钟…", "Checking; this can take a minute or two…")
        case .wCheckResult: return ("结果", "Result")
        case .wCheckPassed: return ("核心机制在这台 Mac 上有效。", "The core mechanism works on this Mac.")
        case .wCheckFailed: return ("有检查没有通过，见下。", "Some checks did not pass; see below.")
        case .wCheckAboveTested: return ("这台 Mac 的系统高于测试过的最高版本（{tested}）。把报告发给开发者，有助于确认兼容性。", "This Mac's system is newer than the newest one tested ({tested}). Sending the report to the developer helps to confirm that it works.")
        case .wCheckUnavailable: return ("自检没有完成：{reason}", "The self-check did not finish: {reason}")
        case .wCopyReport: return ("拷贝报告", "Copy the Report")
        case .wReportCopied:
            return ("报告已拷贝。60 秒后剪贴板会被清空，请尽快粘贴。", "The report is on the clipboard. It is cleared after 60 seconds, so paste it soon.")
        case .wReport: return ("报告全文", "The report")
        case .wSettingsStart: return ("启动", "Starting")
        case .wLoginToggle: return ("登录时启动 ZoneCloak", "Start ZoneCloak at login")
        case .wLoginOnDetail: return ("登录后在菜单栏里运行，不弹出窗口。", "Runs in the menu bar after login, without showing its window.")
        case .wLoginOffDetail: return ("关闭时，重启电脑后要手动打开 ZoneCloak 才有保护。", "When off, there is no protection after a restart until you open ZoneCloak.")
        case .wRestoreSection: return ("还原", "Restoring")
        case .wRestoreText: return ("撤销 ZoneCloak 在它自己的文件之外做过的每一处改动，并关闭保护。应用的规则保留。", "Undoes every change ZoneCloak made outside its own files and switches protection off. The rules for apps are kept.")
        case .wRestoreButton: return ("全部还原…", "Restore Everything…")
        case .wAbout: return ("关于", "About")
        case .wVersion: return ("版本", "Version")
        case .wUpdateText: return ("更新或卸载：到发布页找到对应的命令，在“终端”里运行一次。", "To update or uninstall: find the command on the releases page and run it once in Terminal.")
        case .wOpenReleases: return ("打开发布页", "Open the Releases Page")
        case .wQuitButton: return ("退出 ZoneCloak…", "Quit ZoneCloak…")
        case .wConfirmRestoreTitle: return ("全部还原？", "Restore everything?")
        case .wConfirmRestoreText: return ("登录项和 ZoneCloak 在系统里设置过的其他内容会被撤销，保护关闭。仍带着目标时区运行的应用保持原样，直到你重启它们。", "The login item and whatever else ZoneCloak set on the system are taken back, and protection is switched off. Apps still running with the target zone stay as they are until you restart them.")
        case .wConfirmRestoreButton: return ("全部还原", "Restore Everything")
        case .wConfirmQuitTitle: return ("退出 ZoneCloak？", "Quit ZoneCloak?")
        case .wConfirmQuitText: return ("退出后不再有保护：之后启动的应用使用真实时区，已在运行的应用保持不变。", "After it quits there is no protection: apps started from then on use the real zone; apps that are running stay as they are.")
        case .wPendingRestart: return ("{count} 个应用待重启，见“概览”。", "{count} app(s) need a restart; see Overview.")
        case .wRestoreSwitchedOff: return ("保护已关闭；需要时在“概览”里重新打开。", "Protection is now off; switch it on again in Overview when you want it.")
        case .wWrongZoneRunning: return ("{app} 正带着别的时区运行，没有交给它任何东西。先重启它。", "{app} is running in a different zone; nothing was handed to it. Restart it first.")
        case .wNotManaged: return ("{app} 没有规则。先在“应用”里添加它。", "{app} has no rule. Add it under Apps first.")
        case .wKeptClosed: return ("{app} 保持关闭，ZoneCloak 不会重开它。", "{app} stays closed; ZoneCloak will not reopen it.")
        case .stateAwaitingAnswer: return ("已被退出，等你决定是否重开", "was quit; waiting for you to say whether to reopen it")
        case .wStaleOffText:
            return ("保护已关闭，它却还带着之前给它的时区在运行。重启一次即可回到真实时区。",
                    "Protection is off, yet it still runs with the zone it was given. One restart returns it to the real zone.")
        case .wAppsProtectionOff:
            return ("保护已关闭：现在启动的应用都用真实时区，规则暂不生效。", "Protection is off: apps started now use the real zone, and the rules below are not applied.")
        case .wSwitchOnButton: return ("开启保护", "Switch On")
        case .wEvidenceVerified: return ("检查确认它用的就是它该用的时区。", "A check has confirmed that it uses the zone it should.")
        case .wEvidenceInjected:
            return ("它是带着该用的时区启动的。应用内部的效果没有单独检查；“自检”检查的是这台 Mac 上的机制。",
                    "It was started with the zone it should have. The effect inside the app was not checked on its own; the self-check tests the mechanism on this Mac.")
        case .wEvidencePresumed:
            return ("按它的启动方式推断，它用的应该是该用的时区；没有直接证据。", "Going by how it was started it should be using the right zone; there is no direct evidence.")
        case .wEvidenceNative:
            return ("它该用的时区就是这台 Mac 自己的时区，不需要改动任何东西。", "The zone it should have is this Mac's own, so nothing has to be changed.")
        case .wExternalText:
            return ("“外部实例”是别的程序按自己的方式启动的（例如带着专用的参数），ZoneCloak 不动它们。",
                    "“External” instances were started by something else in its own way (with arguments of its own, for instance); ZoneCloak leaves them alone.")
        case .wQuitting: return ("ZoneCloak 正在退出…", "ZoneCloak is quitting…")
        case .wRuleSet: return ("{app}：{mode}；在 ZoneCloak 之外启动时：{enforce}", "{app}: {mode}; when started outside ZoneCloak: {enforce}")
        case .wCannotHaveRule: return ("{app} 不能添加规则。", "{app} cannot have a rule.")
        default: return environment(key)
        }
    }

    /// The environment check. Its lines say what is the case and what to do, never a zone name,
    /// a city, a computer name or an address: the report is made to be pasted elsewhere.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func environment(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .envVerdictGood: return ("正常", "OK")
        case .envVerdictInfo: return ("说明", "Note")
        case .envVerdictAttention: return ("注意", "Look")
        case .envVerdictProblem: return ("问题", "Problem")
        case .envReportTitle: return ("ZoneCloak {version} 环境检查 · macOS {os}", "ZoneCloak {version} environment check · macOS {os}")
        case .envReportPrivacy:
            return ("报告只写结论，不含时区名、城市、电脑名称和任何地址。", "The report holds conclusions only: no zone names, cities, computer names or addresses.")

        case .envVPNTunnel:
            return ("VPN：去往互联网的流量走隧道网卡。客户端按规则让哪些连接直连，从这里看不出来；需要保护时请用全局模式。",
                    "VPN: traffic to the internet goes through a tunnel interface. Which connections the client sends direct by its rules cannot be seen from here; use global mode when protection matters.")
        case .envVPNProxyNotListening:
            return ("VPN：系统代理指向这台 Mac 上的一个端口，那里却没有程序在监听，代理客户端可能已经退出。遵从系统代理的应用连不上网，其余的直接用真实网络。",
                    "VPN: the system proxy points at a port on this Mac where nothing listens; the proxy client may have quit. Apps that follow the system proxy cannot connect, the rest use the real network directly.")
        case .envVPNOffline: return ("网络：没有去往互联网的路由（没有联网）。", "Network: there is no route to the internet (offline).")
        case .envVPNNone:
            return ("VPN：去往互联网的流量走 Wi‑Fi 或以太网，也没有设系统代理：所有应用都直接用真实网络。（若是路由器在替这台 Mac 走代理，这里看不出来。）",
                    "VPN: traffic to the internet goes through Wi‑Fi or Ethernet and no system proxy is set: every app uses the real network directly. (If a router proxies for this Mac, that cannot be seen from here.)")
        case .envVPNUnknown:
            return ("VPN：看不出去往互联网的流量走哪块网卡，也没有设系统代理。", "VPN: it cannot be told which interface traffic to the internet uses, and no system proxy is set.")
        case .envVPNProxyOnly:
            return ("VPN：只开了系统代理，流量不走隧道网卡。不遵从系统代理的应用（多数命令行工具、部分原生应用、所有 UDP 流量）直接用真实网络。",
                    "VPN: only the system proxy is on; traffic does not go through a tunnel interface. Apps that ignore the proxy (most command-line tools, some native apps, all UDP traffic) use the real network directly.")
        case .envVPNProxyRemote:
            return ("VPN：系统代理指向另一台机器，流量不走隧道网卡。不遵从系统代理的应用直接用真实网络。",
                    "VPN: the system proxy points at another machine and traffic does not go through a tunnel interface. Apps that ignore the proxy use the real network directly.")
        case .envVPNAutomaticProxy:
            return ("VPN：系统代理用的是自动配置，哪些连接走代理由配置逐个决定；流量不走隧道网卡。",
                    "VPN: the system proxy is configured automatically, which decides connection by connection; traffic does not go through a tunnel interface.")
        case .envAdviceUseTUN:
            return ("在客户端里打开 TUN（增强模式），让所有应用的流量都进入隧道。", "Turn on TUN (enhanced mode) in the client, so that every app's traffic enters the tunnel.")
        case .envAdviceProxyNotListening:
            return ("启动 VPN 客户端，或在系统设置里关掉代理。", "Start the VPN client, or turn the proxy off in System Settings.")

        case .envIPv6None:
            return ("IPv6：没有去往互联网的 IPv6 路由，不会有 IPv6 流量绕开隧道。", "IPv6: there is no IPv6 route to the internet, so no IPv6 traffic can go around the tunnel.")
        case .envIPv6Tunnel: return ("IPv6：去往互联网的 IPv6 流量也走隧道网卡。", "IPv6: IPv6 traffic to the internet goes through the tunnel interface too.")
        case .envIPv6Physical:
            return ("IPv6：去往互联网的 IPv6 流量走 Wi‑Fi 或以太网，绕开了 VPN：能用 IPv6 访问的网站和应用看到的是真实地址。",
                    "IPv6: IPv6 traffic to the internet goes through Wi‑Fi or Ethernet, around the VPN: sites and apps reached over IPv6 see the real address.")
        case .envIPv6Unknown: return ("IPv6：看不出 IPv6 流量走哪块网卡。", "IPv6: it cannot be told which interface IPv6 traffic uses.")
        case .envAdviceIPv6LinkLocal:
            return ("系统设置 > 网络 > Wi‑Fi（或以太网）> 详细信息… > TCP/IP，把“配置 IPv6”改成“仅本地链接”。",
                    "System Settings > Network > Wi‑Fi (or Ethernet) > Details… > TCP/IP: set Configure IPv6 to Link-local only.")
        case .envAdviceIPv6Tunnel:
            return ("这个网络只有 IPv6，关掉它会断网：在客户端里打开 IPv6，让隧道也接管 IPv6 流量。",
                    "This network has only IPv6, and turning it off would cut the Mac off: turn IPv6 on in the client, so that the tunnel takes IPv6 traffic too.")
        case .envAdviceIPv6OnlyNetwork:
            return ("这个网络只有 IPv6，地址去不掉：要藏住它，就换一个有 IPv4 的网络，或让路由器替这台 Mac 走 VPN。",
                    "This network has only IPv6, so the address cannot go: to hide it, use a network with IPv4, or have a router take this Mac through the VPN.")
        case .envIPv6AddressPresent:
            return ("IPv6 地址：Wi‑Fi、以太网等不是隧道的网卡上有运营商分配的公网 IPv6 地址。任何应用不用联网就能读到它，地址前缀指向你的运营商和所在国家。",
                    "IPv6 address: an interface that is not a tunnel (Wi‑Fi, Ethernet and the like) holds a public IPv6 address from the provider. Any app can read it without going online, and its prefix points to your provider and country.")
        case .envIPv6AddressAbsent:
            return ("IPv6 地址：不是隧道的网卡上都没有公网 IPv6 地址。", "IPv6 address: no interface outside the tunnel holds a public IPv6 address.")

        case .envDNSPhysical:
            return ("DNS：至少有一个 DNS 服务器经 Wi‑Fi 或以太网访问，绕开了 VPN：它（通常是运营商或路由器）看得到你查询的域名，网页的 DNS 泄漏测试也看得到它。",
                    "DNS: at least one DNS server is reached through Wi‑Fi or Ethernet, around the VPN: it (usually the provider or the router) sees the names you look up, and a web DNS leak test sees it.")
        case .envDNSBound:
            return ("DNS：DNS 服务器是网络自动下发的，系统把对它们的查询绑在 Wi‑Fi 或以太网上，查询绕开了隧道：运营商或路由器看得到你查询的域名，网页的 DNS 泄漏测试也看得到它们。",
                    "DNS: the DNS servers were handed out by the network, and the system binds queries to them to Wi‑Fi or Ethernet, so they go around the tunnel: the provider or the router sees the names you look up, and a web DNS leak test sees them.")
        case .envDNSUnknown:
            return ("DNS：读不到系统的 DNS 服务器，或看不出它们走哪块网卡。", "DNS: the system's DNS servers could not be read, or which interface they use could not be told.")
        case .envDNSLocal:
            return ("DNS：系统的 DNS 查询交给这台 Mac 上的一个程序回答（多半是 VPN 客户端）。它是谁、自己再向哪里查询，从这里看不出来。",
                    "DNS: the system's DNS queries go to a program on this Mac (most likely the VPN client). Which program, and where it asks in turn, cannot be seen from here.")
        case .envDNSNoRoute: return ("DNS：没有去往 DNS 服务器的路由。", "DNS: there is no route to the DNS servers.")
        case .envDNSFakeIP:
            return ("DNS：系统的 DNS 服务器是隧道里由 VPN 客户端回答的地址。客户端自己向上游查询时是否也经代理，从这里看不出来。",
                    "DNS: the system's DNS server is an address inside the tunnel that the VPN client answers. Whether the client's own upstream queries go through the proxy as well cannot be seen from here.")
        case .envDNSTunnel:
            return ("DNS：系统的 DNS 服务器经隧道访问。VPN 客户端自己向上游查询时是否也经代理，从这里看不出来。",
                    "DNS: the system's DNS servers are reached through the tunnel. Whether the VPN client's own upstream queries go through the proxy as well cannot be seen from here.")
        case .envAdviceDNS:
            return ("系统设置 > 网络 > Wi‑Fi（或以太网）> 详细信息… > DNS：手动填一个经隧道访问的 DNS 服务器（例如 VPN 客户端提供的 DNS 地址），或打开客户端里设置系统 DNS 的选项。网络自动下发的 DNS 会被系统绑在 Wi‑Fi 上，手动填的不会；路由器的地址则总是直接走 Wi‑Fi。",
                    "System Settings > Network > Wi‑Fi (or Ethernet) > Details… > DNS: enter by hand a DNS server the tunnel carries (the DNS address the VPN client offers, for example), or turn on the client's option that sets the system DNS. The system binds DNS handed out by the network to Wi‑Fi, but not servers entered by hand; the router's address is always reached straight over Wi‑Fi.")
        case .envAdviceDNSLocal:
            return ("在客户端里用假 IP（fake-ip）模式，或让它的上游 DNS 也经代理查询。", "In the client, use fake-IP mode, or have its upstream DNS queries go through the proxy too.")

        case .envZoneIsTarget:
            return ("系统时区：就是 ZoneCloak 的目标时区，所有应用看到的都是它。", "System zone: it is ZoneCloak's target zone, and every app sees it.")
        case .envZoneNotTarget:
            return ("系统时区：与 ZoneCloak 的目标时区不同。不是由 ZoneCloak 启动的应用（从程序坞、访达或链接打开的）看到的是系统时区。",
                    "System zone: it differs from ZoneCloak's target zone. Apps not started by ZoneCloak (opened from the Dock, Finder or a link) see the system zone.")
        case .envZoneNoTarget:
            return ("系统时区：ZoneCloak 还没有选定目标时区，无从比较。", "System zone: ZoneCloak has no target zone yet, so there is nothing to compare it with.")
        case .envZoneLinkUnusual:
            return ("系统时区：/etc/localtime 不是指向时区库的标准链接，读不出系统时区。",
                    "System zone: /etc/localtime is not the standard link into the zone database, so the system zone cannot be read.")
        case .envAdviceSetSystemZone:
            return ("0.3.0 之前请手动设置：系统设置 > 通用 > 日期与时间，关掉自动设定时区，把“最近的城市”改成 VPN 所在地的城市。",
                    "Until 0.3.0, set it by hand: System Settings > General > Date & Time, turn off automatic time zone and set Closest City to a city where the VPN exits.")
        case .envAdviceChooseZone: return ("在“时区”页选定 VPN 所在地的时区。", "Choose the VPN's zone on the Zone page.")

        case .envCityNone:
            return ("所选城市：在系统偏好里记城市的已知位置都没有找到它（较新的系统也可能存在别处）。",
                    "Selected city: none was found where the system preferences have kept it (newer systems may keep it elsewhere).")
        case .envCityOther:
            return ("所选城市：系统偏好里记下的城市不在应用应当看到的那个时区。应用不需要任何授权就能读到这个城市和它的经纬度。",
                    "Selected city: the city kept in the system preferences is not in the zone apps are meant to see. Apps can read that city and its coordinates without asking for anything.")
        case .envCityUnreadable:
            return ("所选城市：系统偏好里记着城市，但看不出它属于哪个时区。应用不需要任何授权就能读到它。",
                    "Selected city: the system preferences keep a city, but its zone cannot be told. Apps can read it without asking for anything.")
        case .envCitySame:
            return ("所选城市：系统偏好里记下的城市在应用应当看到的那个时区里。", "Selected city: the city kept in the system preferences is in the zone apps are meant to see.")
        case .envAdviceCity:
            return ("系统设置 > 通用 > 日期与时间：关掉自动设定时区，在“最近的城市”里选一个 VPN 所在地的城市，再检查一次。仍然报这一项的话，是系统早先留下的记录，改设置不会改写它；0.3.0 的系统助手会清掉它。",
                    "System Settings > General > Date & Time: turn off automatic time zone, pick a city where the VPN exits under Closest City, and check again. If this is still reported, it is an entry the system left earlier, which the setting does not rewrite; the system helper of 0.3.0 removes it.")

        case .envAdviceCityUnreadable:
            return ("系统设置 > 通用 > 日期与时间：确认“最近的城市”是 VPN 所在地的城市。较新的系统用地图编号记下城市，从这里读不出是哪里，所以改完这一项也不会变成“正常”。",
                    "System Settings > General > Date & Time: make sure Closest City is a city where the VPN exits. Newer systems keep the city as a map identifier, which cannot be read here, so this line stays as it is after the change.")
        case .envLocationOn:
            return ("定位服务：开着。获得授权的应用能拿到这台 Mac 的真实位置，与 VPN 无关。", "Location Services: on. Apps you have allowed get this Mac's real location, whatever the VPN does.")
        case .envLocationOff: return ("定位服务：关着。", "Location Services: off.")
        case .envLocationUnknown: return ("定位服务：读不到它的状态。", "Location Services: its state could not be read.")
        case .envAdviceLocation:
            return ("系统设置 > 隐私与安全性 > 定位服务，关掉最上面的开关（“查找”将无法定位这台 Mac）。",
                    "System Settings > Privacy & Security > Location Services: turn off the switch at the top (Find My can then no longer locate this Mac).")

        case .envAutomaticZoneMoot:
            return ("自动设定时区：定位服务关着，它改不了时区。", "Automatic time zone: with Location Services off it cannot change the zone.")
        case .envAutomaticZoneOn:
            return ("自动设定时区：开着。系统会按真实位置把时区改回去。", "Automatic time zone: on. The system sets the zone back to the real location.")
        case .envAutomaticZoneOff: return ("自动设定时区：关着。", "Automatic time zone: off.")
        case .envAutomaticZoneOldRecord:
            return ("自动设定时区：普通程序读不到现在的设置；能读到的只有一份旧记录，它和实际设置不一定一致。",
                    "Automatic time zone: an ordinary program cannot read the current setting; what can be read is an old record, which does not always match it.")
        case .envAutomaticZoneUnknown: return ("自动设定时区：读不到它的状态。", "Automatic time zone: its state could not be read.")
        case .envAdviceAutomaticZone:
            return ("系统设置 > 通用 > 日期与时间，关掉自动设定时区；关掉定位服务也能让它失效。",
                    "System Settings > General > Date & Time: turn off automatic time zone; turning off Location Services also stops it.")

        case .envComputerNamePersonal:
            return ("电脑名称：看起来带着人名。同一网络里的设备、隔空投送和应用都能看到它。",
                    "Computer name: it seems to carry a person's name. Devices on the same network, AirDrop and apps can all see it.")
        case .envComputerNameGeneric: return ("电脑名称：没有看出人名。", "Computer name: no person's name was found in it.")
        case .envComputerNameUnknown: return ("电脑名称：读不到。", "Computer name: it could not be read.")
        case .envAdviceComputerName:
            return ("系统设置 > 通用 > 关于本机，把名称改成通用的（例如 MacBook）；系统设置 > 通用 > 共享 里的“本地主机名”也一并改掉。",
                    "System Settings > General > About: give it a generic name (MacBook, say); change the Local hostname under General > Sharing as well.")

        case .envSIPOn: return ("系统完整性保护（SIP）：开着。", "System Integrity Protection: on.")
        case .envSIPOff: return ("系统完整性保护（SIP）：关着。", "System Integrity Protection: off.")
        case .envSIPUnknown:
            return ("系统完整性保护（SIP）：读不到，或只开了一部分。", "System Integrity Protection: unreadable, or only partly on.")

        case .wEnvSection: return ("环境检查", "Environment Check")
        case .wEnvAbout:
            return ("只读检查：不需要管理员权限，不向外发出任何请求。看的是这台 Mac 让其他应用看到的东西：流量走不走 VPN、IPv6 与 DNS、系统时区、系统记下的城市、定位服务、电脑名称。报告只写结论，不含时区名、城市和地址。",
                    "A read-only check: it needs no administrator rights and sends nothing out of this Mac. It looks at what this Mac shows other apps: whether traffic goes through the VPN, IPv6 and DNS, the system zone, the city the system keeps, Location Services, the computer's name. The report holds conclusions only: no zone names, cities or addresses.")
        case .wEnvRun: return ("检查环境", "Check Environment")
        case .wEnvRunning: return ("正在检查…", "Checking…")
        case .wEnvNothingFound: return ("没有发现问题。", "Nothing to fix was found.")
        case .wEnvFound: return ("问题 {problems} 个，需要注意 {attention} 处。", "Problems: {problems} · To look at: {attention}")
        case .wEnvUnavailable: return ("环境检查没有完成：{reason}", "The environment check did not finish: {reason}")
        case .wLimitsBanner:
            return ("0.2 版的局限：只有经 ZoneCloak 启动的应用带着目标时区，从程序坞、访达或链接打开的先用系统时区；应用自己也能看出时区被改过。0.3.0 之前，最稳妥的是手动把系统时区设成 VPN 所在地，并关掉自动设定时区和定位服务。“环境检查”会逐项核对。",
                    "Limits of version 0.2: only apps started by ZoneCloak get the target zone; apps opened from the Dock, Finder or a link start with the system zone, and an app can tell that its zone was changed. Until 0.3.0 the safe course is to set the system zone to the VPN's location by hand and to turn off automatic time zone and Location Services. The environment check goes through these one by one.")
        case .wLimitsCheck: return ("检查环境", "Check Environment")
        case .cliEnvironmentUnavailable:
            return ("环境检查没有在规定时间内完成。", "The environment check did not finish in time.")
        default: return (key.rawValue, key.rawValue)
        }
    }
}
