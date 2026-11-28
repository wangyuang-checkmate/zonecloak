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
    case noApps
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
        case .noApps: return ("还没有选择应用", "No apps selected yet")
        }
    }
}
