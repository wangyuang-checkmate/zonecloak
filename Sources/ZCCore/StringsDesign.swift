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
        case .pillFrozen: return ("已冻结", "Frozen")
        case .pillResuming: return ("即将恢复", "Resuming")
        case .pillConnecting: return ("正在连接", "Connecting")
        case .pillOff: return ("保护已关闭", "Protection off")
        case .pillNoApps: return ("尚无应用", "No apps yet")
        case .pillEnding: return ("正在结束会话", "Session ending")
        case .pillNotInstalled: return ("未安装", "Not installed")
        case .pillNoHelper: return ("助手无应答", "Helper silent")
        case .heroZoneManual: return ("手动设定", "Set by hand")
        case .copyCommandHelp: return ("拷贝这条命令", "Copy this command")
        default: return (key.rawValue, key.rawValue)
        }
    }
}
