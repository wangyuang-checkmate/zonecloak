import Foundation

// The texts of the redesigned window and menu (0.4.2). One more table of `Strings`, in a file of
// its own: the keys are in `StringKey`, and the test that keeps both languages in step covers them
// like every other.
//
// The pills are a word or two: the sidebar has room for little more, and the hero card beside
// them says the whole sentence. None of them names a zone, a city or a node.

extension Strings {
    // swiftlint:disable:next cyclomatic_complexity
    static func design(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .pillProtected: return ("已受保护", "Protected")
        case .pillFrozen: return ("已暂停", "Paused")
        case .pillResuming: return ("即将恢复", "Resuming")
        case .pillConnecting: return ("正在连接", "Connecting")
        case .pillOff: return ("已关闭", "Off")
        case .pillNoApps: return ("未添加 App", "No Apps")
        case .pillEnding: return ("正在注销", "Logging Out")
        case .pillNotInstalled: return ("未安装", "Not installed")
        case .pillNoHelper: return ("助手无响应", "Helper Not Responding")
        case .heroZoneManual: return ("手动设定", "Set Manually")
        default: return redesign(key)
        }
    }
}
