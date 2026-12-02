import Foundation

// What the 0.3.0 agent says on the command line, in Chinese and English: the answers to the
// commands 0.3.0 retired, and `zonecloak status`. The window's words are in Strings.swift; these
// are kept apart so that the two can change without stepping on each other. Parameters are
// written as `{name}`, as there. Nothing here names a zone, an address, a city or a node.

public enum AgentTextKey: String, CaseIterable, Sendable {
    case retired
    case needsAdministrator
    case autostartLaunchAgent
    case autostartOldItemRemoved
    case autostartNothing
    case autostartFailed
    case restoreAgentDone
    case restoreHelperByUninstaller
    case doctorHelperAnswered
    case doctorHelperSilent
    case statusProtected
    case statusFrozen
    case statusThawing
    case statusFrozenByAgent
    case statusOff
    case statusConnecting
    case statusNotInstalled
    case statusSessionEnding
    case statusHelperNotAnswering
    case statusNothingProtected
    case statusHelperAnswers
    case statusHelperSilent
    case statusReasons
    case statusExitConfirmed
    case statusExitUnconfirmed
    case statusExitDirect
    case statusExitUnstable
    case statusExitStopped
    case statusExitFailed
    case statusClientRead
    case statusClientLocked
    case statusClientNone
    case statusClientConflicting
    case statusClientNotLooked
    case statusFakeIPYes
    case statusFakeIPNo
    case statusFakeIPUnknown
    case statusRestart
    case statusAdvice
    case statusProtectedApps
}

public enum AgentText {
    public static func text(_ key: AgentTextKey, _ language: Language, _ parameters: [String: String] = [:]) -> String {
        let pair = template(key)
        var out = language == .zhHans ? pair.zh : pair.en
        for (name, value) in parameters { out = out.replacingOccurrences(of: "{\(name)}", with: value) }
        return out
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func template(_ key: AgentTextKey) -> (zh: String, en: String) {
        switch key {
        case .retired:
            return ("ZoneCloak 0.3 按 VPN 出口直接设定系统时区，不再给单个应用另配时区，这个命令已经取消。请在窗口里操作：zonecloak show",
                    "ZoneCloak 0.3 sets the system time zone itself, from the VPN exit: apps no longer get a zone of their own, "
                        + "and this command is gone. Use the window: zonecloak show")
        case .needsAdministrator:
            return ("打开或关闭保护需要管理员确认，只能在窗口的“设置”页里点按钮：zonecloak show settings",
                    "Switching protection on or off needs an administrator, and only a click in the window can ask for one: "
                        + "zonecloak show settings")
        case .autostartLaunchAgent:
            return ("ZoneCloak 0.3 由安装程序设置的登录代理（LaunchAgent）启动；如果它没有启动，请重新运行安装程序。",
                    "ZoneCloak 0.3 is started by the LaunchAgent the installer set up; if it does not start, run the installer again.")
        case .autostartOldItemRemoved:
            return ("已移除 ZoneCloak 0.2 的登录项。", "The login item of ZoneCloak 0.2 is removed.")
        case .autostartNothing:
            return ("没有 ZoneCloak 0.2 的登录项需要移除。", "There is no login item of ZoneCloak 0.2 to remove.")
        case .autostartFailed:
            return ("ZoneCloak 0.2 的登录项未能移除。", "The login item of ZoneCloak 0.2 could not be removed.")
        case .restoreAgentDone:
            return ("已还原 ZoneCloak 在你自己的设置里做的 {count} 处改动。", "{count} change(s) ZoneCloak made in your own settings undone.")
        case .restoreHelperByUninstaller:
            return ("系统助手做的改动（系统时区、隐私修正）由卸载程序以管理员身份还原。",
                    "What the system helper changed (the system time zone, the privacy fixes) is put back by the uninstaller, as an administrator.")
        case .doctorHelperAnswered:
            return ("系统助手已回应并运行了只读自检；结果见窗口的“自检”页：zonecloak show check",
                    "The system helper answered and ran its read-only self-test; see the Self-check page of the window: zonecloak show check")
        case .doctorHelperSilent:
            return ("系统助手没有回应。", "The system helper does not answer.")
        case .statusProtected:
            return ("受保护：受保护的应用在验证过的出口时区下运行。", "Protected: the protected apps run under a verified exit zone.")
        case .statusFrozen:
            return ("已冻结：受保护的应用已暂停。", "Frozen: the protected apps are stopped.")
        case .statusThawing:
            return ("即将解冻：一切已恢复正常，受保护的应用片刻后继续运行。",
                    "Thawing: everything is in order again; the protected apps go on in a moment.")
        case .statusFrozenByAgent:
            return ("已冻结：系统助手没有回应，ZoneCloak 自己暂停了受保护的应用。",
                    "Frozen: the system helper does not answer, and ZoneCloak stopped the protected apps itself.")
        case .statusOff:
            return ("保护已关闭。", "Protection is off.")
        case .statusConnecting:
            return ("正在连接系统助手…", "Connecting to the system helper…")
        case .statusNotInstalled:
            return ("没有安装：这一份 ZoneCloak 没有系统助手，不能改时区，也不能冻结应用。请运行发布页上的安装命令。",
                    "Not installed: this copy of ZoneCloak has no system helper, so it can neither set the time zone nor freeze apps. "
                        + "Run the install command from the releases page.")
        case .statusSessionEnding:
            return ("会话正在结束：最多 3 分钟内受保护的应用不冻结，好让它们正常退出。",
                    "The session is ending: for up to three minutes the protected apps are not frozen, so that they can quit normally.")
        case .statusHelperNotAnswering:
            return ("系统助手没有回应：时区不跟随出口；ZoneCloak 也没有要代为冻结的应用。",
                    "The system helper does not answer: the time zone does not follow the exit, and ZoneCloak has no app to freeze in its place.")
        case .statusNothingProtected:
            return ("还没有受保护的应用。", "No app is protected yet.")
        case .statusHelperAnswers:
            return ("系统助手：有回应", "system helper: answers")
        case .statusHelperSilent:
            return ("系统助手：{seconds} 秒没有回应", "system helper: no answer for {seconds} s")
        case .statusReasons:
            return ("原因：{reasons}", "why: {reasons}")
        case .statusExitConfirmed:
            return ("出口：已确认", "exit: confirmed")
        case .statusExitUnconfirmed:
            return ("出口：未确认", "exit: not confirmed")
        case .statusExitDirect:
            return ("出口：直连（本机网络）", "exit: direct (this network's own)")
        case .statusExitUnstable:
            return ("出口：在地区之间跳动", "exit: alternating between regions")
        case .statusExitStopped:
            return ("出口：地区变化太频繁，已停止跟随", "exit: following stopped after too many region changes")
        case .statusExitFailed:
            return ("出口：检查失败，稍后重试", "exit: the check failed and is tried again")
        case .statusClientRead:
            return ("VPN 客户端：已读取（{mode}，TUN {tun}）", "VPN client: read ({mode}, TUN {tun})")
        case .statusClientLocked:
            return ("VPN 客户端：控制接口需要密钥，读不到", "VPN client: its control interface wants a secret and cannot be read")
        case .statusClientNone:
            return ("VPN 客户端：没有找到控制接口", "VPN client: no control interface found")
        case .statusClientConflicting:
            return ("VPN 客户端：多个控制接口的说法不一致", "VPN client: several control interfaces disagree")
        case .statusClientNotLooked:
            return ("VPN 客户端：还没有读取", "VPN client: not read yet")
        case .statusFakeIPYes:
            return ("DNS：客户端以 fake-IP 回答", "DNS: the client answers with fake IPs")
        case .statusFakeIPNo:
            return ("DNS：没有以 fake-IP 回答", "DNS: not answered with fake IPs")
        case .statusFakeIPUnknown:
            return ("DNS：还不知道", "DNS: not known yet")
        case .statusRestart:
            return ("建议重启：{count} 个应用", "restart recommended: {count} apps")
        case .statusAdvice:
            return ("可以做：{advice}", "to do: {advice}")
        case .statusProtectedApps:
            return ("受保护的应用：{count} 个", "protected apps: {count}")
        }
    }
}

/// `zonecloak status --json` in 0.3.0: the protection as conclusions, without any zone, address,
/// node or app name (the request channel is open to every program of the user).
public struct AgentStatusReport: Equatable, Codable, Sendable {
    public var version: String
    /// Whether this copy is installed with its system helper; absent when not known.
    public var helperInstalled: Bool?
    public var sessionEnding: Bool
    public var helperReachable: Bool
    public var enabled: Bool
    public var frozen: Bool
    public var frozenByAgent: Bool
    public var isProtected: Bool
    public var reasons: [String]
    public var advice: [String]
    public var exit: String
    public var helperExit: String?
    public var client: String
    public var dnsFakeIP: Bool?
    public var protectedApps: Int
    public var restartRecommended: Int
    public var cannotHide: [String]

    public init(version: String, snapshot: ProtectionSnapshot, client: ClientObservation?, dnsFakeIP: Bool?, protectedApps: Int,
                restart: Int) {
        self.version = version
        helperInstalled = snapshot.helperInstalled
        sessionEnding = snapshot.sessionEnding
        helperReachable = snapshot.helperReachable
        enabled = snapshot.enabled
        frozen = snapshot.frozen
        frozenByAgent = snapshot.agentFreezes
        isProtected = snapshot.isProtected
        reasons = snapshot.reasons.flatMap(\.reasons).map(\.rawValue)
        advice = snapshot.whatToDo.map(\.description)
        exit = AgentStatusReport.word(snapshot.exit)
        helperExit = snapshot.helperExit.map { "\($0)" }
        self.client = AgentStatusReport.word(client)
        self.dnsFakeIP = dnsFakeIP
        self.protectedApps = protectedApps
        restartRecommended = restart
        cannotHide = snapshot.cannotHide.map(\.rawValue)
    }

    static func word(_ exit: ExitFollowStatus) -> String {
        switch exit {
        case .unconfirmed: return "unconfirmed"
        case .confirmed: return "confirmed"
        case .direct: return "direct"
        case .unstable: return "unstable"
        case .stoppedFollowing: return "stoppedFollowing"
        case .failed(let failure): return "failed:" + failure.rawValue
        }
    }

    static func word(_ client: ClientObservation?) -> String {
        guard let client = client else { return "notLooked" }
        switch client.status {
        case .noInterface: return "none"
        case .locked: return "locked"
        case .conflicting: return "conflicting"
        case .read: return "read"
        }
    }
}

public enum AgentStatus {
    /// The text of `zonecloak status`.
    public static func text(_ snapshot: ProtectionSnapshot, client: ClientObservation?, dnsFakeIP: Bool?, protectedApps: Int?,
                            restart: [BundleID], silentFor: Double, language: Language) -> String {
        func t(_ key: AgentTextKey, _ parameters: [String: String] = [:]) -> String { AgentText.text(key, language, parameters) }
        var lines: [String] = []
        // In the order of the window's headline (`ProtectionHeadline`).
        if snapshot.helperInstalled == false {
            lines.append(t(.statusNotInstalled))
        } else if !snapshot.enabled {
            lines.append(t(.statusOff))
        } else if snapshot.sessionEnding {
            lines.append(t(.statusSessionEnding))
        } else if protectedApps == 0 {
            lines.append(t(.statusNothingProtected))
        } else if snapshot.agentFreezes {
            lines.append(t(.statusFrozenByAgent))
        } else if !snapshot.helperReachable {
            lines.append(t(snapshot.helperLongSilent ? .statusHelperNotAnswering : .statusConnecting))
        } else if snapshot.frozen {
            lines.append(t(snapshot.reasons.isEmpty ? .statusThawing : .statusFrozen))
        } else {
            lines.append(t(.statusProtected))
        }
        lines.append(snapshot.helperReachable ? t(.statusHelperAnswers)
                     : t(.statusHelperSilent, ["seconds": silentFor.isFinite ? String(Int(max(0, silentFor))) : "?"]))
        let reasons = snapshot.reasons.flatMap(\.reasons).map(\.rawValue)
        if !reasons.isEmpty { lines.append(t(.statusReasons, ["reasons": reasons.joined(separator: ", ")])) }
        switch snapshot.exit {
        case .confirmed: lines.append(t(.statusExitConfirmed))
        case .unconfirmed: lines.append(t(.statusExitUnconfirmed))
        case .direct: lines.append(t(.statusExitDirect))
        case .unstable: lines.append(t(.statusExitUnstable))
        case .stoppedFollowing: lines.append(t(.statusExitStopped))
        case .failed: lines.append(t(.statusExitFailed))
        }
        switch client?.status {
        case .read(let state, _, _, _)?:
            let tun = state.tunEnabled.map { $0 ? "on" : "off" } ?? "?"
            lines.append(t(.statusClientRead, ["mode": state.mode.rawValue, "tun": tun]))
        case .locked?: lines.append(t(.statusClientLocked))
        case .noInterface?: lines.append(t(.statusClientNone))
        case .conflicting?: lines.append(t(.statusClientConflicting))
        case nil: lines.append(t(.statusClientNotLooked))
        }
        lines.append(t(dnsFakeIP == true ? .statusFakeIPYes : dnsFakeIP == false ? .statusFakeIPNo : .statusFakeIPUnknown))
        if let count = protectedApps { lines.append(t(.statusProtectedApps, ["count": String(count)])) }
        if !restart.isEmpty { lines.append(t(.statusRestart, ["count": String(restart.count)])) }
        let advice = snapshot.whatToDo.map(\.description)
        if !advice.isEmpty { lines.append(t(.statusAdvice, ["advice": advice.joined(separator: "; ")])) }
        return lines.joined(separator: "\n")
    }

    public static func json(_ report: AgentStatusReport) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(report)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
