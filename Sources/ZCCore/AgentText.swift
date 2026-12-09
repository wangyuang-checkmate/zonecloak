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
            return ("ZoneCloak 0.3 起根据 VPN 出口设定系统时区，不再为单个 App 设定时区，此命令已移除。请使用窗口：zonecloak show",
                    "Since 0.3, ZoneCloak sets your Mac's time zone from your VPN location instead of giving each app its own, so this command was removed. Use the window instead: zonecloak show")
        case .needsAdministrator:
            return ("打开或关闭保护需要管理员密码，只能在窗口的“设置”中操作：zonecloak show settings",
                    "Turning protection on or off requires an administrator password, so it can only be done in the window: zonecloak show settings")
        case .autostartLaunchAgent:
            return ("ZoneCloak 0.3 起由安装器设置的后台项目启动。如果没有启动，请重新运行安装器。",
                    "Since 0.3, ZoneCloak starts from the background item the installer sets up. If it doesn't start, run the installer again.")
        case .autostartOldItemRemoved: return ("已移除 ZoneCloak 0.2 的登录项。", "Removed the ZoneCloak 0.2 login item.")
        case .autostartNothing: return ("没有需要移除的 ZoneCloak 0.2 登录项。", "There's no ZoneCloak 0.2 login item to remove.")
        case .autostartFailed: return ("无法移除 ZoneCloak 0.2 的登录项。", "Couldn't remove the ZoneCloak 0.2 login item.")
        case .restoreAgentDone:
            return ("已还原 ZoneCloak 对你的设置所做的改动：{count} 处。",
                    "ZoneCloak's changes to your settings undone: {count}.")
        case .restoreHelperByUninstaller:
            return ("助手所做的改动（系统时区、隐私加固）由卸载器以管理员身份还原。",
                    "The uninstaller undoes what ZoneCloak Helper changed, such as your time zone and privacy fixes.")
        case .doctorHelperAnswered:
            return ("助手已响应并完成只读诊断，结果见窗口的“隐私检查”页：zonecloak show check",
                    "ZoneCloak Helper responded and ran its read-only diagnostics. See the Privacy Check page: zonecloak show check")
        case .doctorHelperSilent: return ("助手无响应。", "ZoneCloak Helper isn't responding.")
        case .statusProtected:
            return ("已受保护：VPN 出口已确认，系统时区与出口一致。",
                    "Protected: Your VPN location is verified, and your time zone matches it.")
        case .statusFrozen: return ("已暂停：受保护的 App 已暂停。", "Paused: Protected apps are paused.")
        case .statusThawing:
            return ("即将恢复运行：各项已正常，受保护的 App 片刻后恢复运行。",
                    "Resuming: Everything checks out. Protected apps resume in a moment.")
        case .statusFrozenByAgent:
            return ("已暂停：助手无响应，受保护的 App 已暂停。",
                    "Paused: ZoneCloak Helper isn't responding, so protected apps are paused.")
        case .statusOff: return ("保护已关闭。", "Protection is off.")
        case .statusConnecting: return ("正在连接助手…", "Connecting to the helper…")
        case .statusNotInstalled:
            return ("未安装：当前副本没有助手，无法修改时区或暂停 App。请运行发布页上的安装命令。",
                    "Not installed: This copy has no helper, so it can't change your time zone or pause apps. Run the install command from the releases page.")
        case .statusSessionEnding:
            return ("正在注销：最多 3 分钟内不暂停受保护的 App，以便其正常退出。",
                    "Logging out: Protected apps aren't paused for up to 3 minutes, so they can quit normally.")
        case .statusHelperNotAnswering:
            return ("助手无响应，时区不会跟随 VPN 出口。",
                    "ZoneCloak Helper isn't responding, so your time zone won't follow the VPN.")
        case .statusNothingProtected: return ("尚未添加受保护的 App。", "No protected apps yet.")
        case .statusHelperAnswers: return ("助手：已响应", "helper: responding")
        case .statusHelperSilent: return ("助手：{seconds} 秒无响应", "helper: not responding for {seconds} s")
        case .statusReasons: return ("原因：{reasons}", "reasons: {reasons}")
        case .statusExitConfirmed: return ("VPN 出口：已确认", "VPN location: verified")
        case .statusExitUnconfirmed: return ("VPN 出口：未确认", "VPN location: not verified")
        case .statusExitDirect: return ("VPN 出口：直连（未经 VPN）", "VPN location: direct, not using the VPN")
        case .statusExitUnstable: return ("VPN 出口：地区反复变化", "VPN location: keeps changing region")
        case .statusExitStopped: return ("VPN 出口：变化过于频繁，已暂停跟随", "VPN location: changed too often, following paused")
        case .statusExitFailed: return ("VPN 出口：检查失败，稍后重试", "VPN location: check failed, retrying later")
        case .statusClientRead: return ("VPN 客户端：已读取（{mode}，TUN {tun}）", "VPN client: read ({mode} · TUN {tun})")
        case .statusClientLocked: return ("VPN 客户端：需要密钥，无法读取", "VPN client: requires a secret, can't be read")
        case .statusClientNone: return ("VPN 客户端：未找到", "VPN client: not found")
        case .statusClientConflicting: return ("VPN 客户端：读取结果互相矛盾", "VPN client: conflicting readings")
        case .statusClientNotLooked: return ("VPN 客户端：尚未读取", "VPN client: not read yet")
        case .statusFakeIPYes: return ("DNS 模式：Fake-IP", "DNS mode: Fake-IP")
        case .statusFakeIPNo: return ("DNS 模式：真实 IP", "DNS mode: Real IP")
        case .statusFakeIPUnknown: return ("DNS 模式：未知", "DNS mode: unknown")
        case .statusRestart: return ("需重新打开的 App：{count} 个", "apps to restart: {count}")
        case .statusAdvice: return ("建议：{advice}", "suggested: {advice}")
        case .statusProtectedApps: return ("受保护的 App：{count} 个", "protected apps: {count}")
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
