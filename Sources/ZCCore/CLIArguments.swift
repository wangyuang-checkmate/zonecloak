import Foundation

/// Parsing of the `zonecloak` command line into a protocol command. Pure, so it is tested on Linux.
public enum CLIArguments {

    public struct Invocation: Equatable, Sendable {
        public var command: CLICommand

        public init(command: CLICommand) {
            self.command = command
        }
    }

    public struct UsageError: Error, Equatable, Sendable {
        public var message: String

        public init(_ message: String) {
            self.message = message
        }
    }

    /// The overview in English; `usage(_:)` gives it in the user's language.
    public static var usage: String { usage(.en) }

    public static func usage(_ language: Language) -> String {
        switch language {
        case .en:
            return """
            usage: zonecloak <command>

              status [--json]                 the protection: protected or frozen, why, what to do
              environment [--json]            check what this Mac shows other apps around the VPN (read-only;
                                              the report holds conclusions, no zone names or addresses)
              doctor                          ask the system helper for its read-only self-test
              show [overview|apps|zone|check|settings]
                                              open the ZoneCloak window, on that page
              update [check|install|status]   look for a new version now, install the one that is waiting,
                                              or say how updates stand (status when nothing is named)
              restore                         undo what ZoneCloak changed in your own settings
              autostart off                   remove the login item of ZoneCloak 0.2
              quit                            quit ZoneCloak (its LaunchAgent starts it again; protection
                                              is switched off in the window)
              version

            ZoneCloak 0.3 sets the system time zone itself, from the VPN exit. The commands of 0.2 that
            gave apps a zone of their own (zone, rule, open, relaunch, cancel, resume, enable, disable)
            are gone: use the window.
            """
        case .zhHans:
            return """
            用法：zonecloak <命令>

              status [--json]                 保护状态：受保护还是已冻结、原因、可以做什么
              environment [--json]            检查这台 Mac 围绕 VPN 让其他应用看到了什么（只读；
                                              报告只写结论，不含时区名和地址）
              doctor                          请系统助手运行只读自检
              show [overview|apps|zone|check|settings]
                                              打开 ZoneCloak 的窗口，并停在指定的那一页
              update [check|install|status]   立即检查新版本、安装已经等着的新版本，
                                              或者说明更新的情况（不写时为 status）
              restore                         撤销 ZoneCloak 在你自己的设置里做过的改动
              autostart off                   移除 ZoneCloak 0.2 的登录项
              quit                            退出 ZoneCloak（它的登录代理会再次启动它；
                                              关闭保护请在窗口里操作）
              version

            ZoneCloak 0.3 按 VPN 出口直接设定系统时区。0.2 中给单个应用另配时区的命令
            （zone、rule、open、relaunch、cancel、resume、enable、disable）已经取消，请在窗口里操作。
            """
        }
    }

    /// Short names for the apps people type most.
    public static let aliases: [String: BundleID] = [
        "chrome": "com.google.Chrome",
        "edge": "com.microsoft.edgemac",
        "firefox": "org.mozilla.firefox",
        "safari": "com.apple.Safari",
    ]

    /// The zone a place name stands for, when it stands for exactly one. Done here, on the command
    /// line's side, so that a request only ever carries a zone identifier.
    static func place(_ text: String, in catalog: ZoneCatalog?, otherwise usage: String, language: Language = .en) -> Result<ZoneID, UsageError> {
        func say(_ zh: String, _ en: String) -> String { language == .zhHans ? zh : en }
        guard let catalog = catalog, !text.isEmpty, text.count <= 60 else { return .failure(UsageError(usage)) }
        let matches = catalog.search(text, limit: 8)
        let wanted = ZoneCatalog.fold(text)
        let exact = Set(matches.filter { ZoneCatalog.fold($0.label) == wanted }.map(\.zone))
        if exact.count == 1, let zone = exact.first { return .success(zone) }
        let none = say("没有叫“\(text)”的时区或地名", "no zone or place called '\(text)'")
        guard !matches.isEmpty else { return .failure(UsageError(none + "\n" + usage)) }
        let list = matches.prefix(6).map { "  \($0.zone)  (\($0.label))" }.joined(separator: "\n")
        let lead = exact.count > 1
            ? say("“\(text)”是不止一个地方的名字：", "'\(text)' is the name of more than one place:")
            : none + say("。相近的有：", ". Close to it:")
        return .failure(UsageError(lead + "\n" + list))
    }

    /// - Parameter resolveApp: turns something that is neither an alias nor a bundle identifier
    ///   (an app path, a display name) into a bundle identifier. Done by the macOS front end.
    /// - Parameter places: the zones this system offers, for looking up a zone by the name of a
    ///   place. Without it only identifiers are accepted.
    /// - Parameter language: the language of the messages for a command line that cannot be understood.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    public static func parse(_ arguments: [String], resolveApp: (String) -> BundleID? = { _ in nil },
                             places: ZoneCatalog? = nil, language: Language = .en) -> Result<Invocation, UsageError> {
        func say(_ zh: String, _ en: String) -> String { language == .zhHans ? zh : en }
        func fail<T>(_ zh: String, _ en: String) -> Result<T, UsageError> { .failure(UsageError(say(zh, en))) }
        let use = say("用法：", "usage: ")
        let appWord = say("<应用>", "<app>")
        let zoneWord = say("<时区>", "<zone>")

        guard let name = arguments.first else { return .failure(UsageError(usage(language))) }
        let rest = Array(arguments.dropFirst())

        func noArguments(_ command: CLICommand) -> Result<Invocation, UsageError> {
            rest.isEmpty ? .success(Invocation(command: command)) : fail("“\(name)”不带参数", "'\(name)' takes no arguments")
        }
        func app(_ token: String) -> Result<BundleID, UsageError> {
            if let known = aliases[token.lowercased()] { return .success(known) }
            if CLIProtocol.isBundleIdentifier(token), !token.hasSuffix(".app") { return .success(token) }
            if let resolved = resolveApp(token), CLIProtocol.isBundleIdentifier(resolved) { return .success(resolved) }
            return fail("不认识的应用“\(token)”", "unknown app '\(token)'")
        }

        switch name {
        case "status":
            guard rest.isEmpty || rest == ["--json"] else { return .failure(UsageError(use + "zonecloak status [--json]")) }
            return .success(Invocation(command: .status(json: rest == ["--json"])))
        case "environment":
            guard rest.isEmpty || rest == ["--json"] else { return .failure(UsageError(use + "zonecloak environment [--json]")) }
            return .success(Invocation(command: .environment(json: rest == ["--json"])))
        case "doctor":
            guard Set(rest).isSubset(of: ["--session", "--browsers"]), Set(rest).count == rest.count else {
                return .failure(UsageError(use + "zonecloak doctor [--session] [--browsers]"))
            }
            return .success(Invocation(command: .doctor(session: rest.contains("--session"), browsers: rest.contains("--browsers"))))
        case "zone":
            let zoneUsage = use + say("zonecloak zone <Region/City 或地名>，例如：zonecloak zone Asia/Tokyo",
                                      "zonecloak zone <Region/City or the name of a place>, for example: zonecloak zone Asia/Tokyo")
            if rest.count == 1, ZoneCatalog.isWellFormed(rest[0]) { return .success(Invocation(command: .setZone(rest[0]))) }
            // A place name may be several words: zonecloak zone New York
            return place(rest.joined(separator: " "), in: places, otherwise: zoneUsage, language: language)
                .map { Invocation(command: .setZone($0)) }
        case "rule":
            let ruleUsage = use + "zonecloak rule set \(appWord) [follow|real|\(zoneWord)] [--auto|--ask]\n"
                + String(repeating: " ", count: use.count) + "zonecloak rule remove \(appWord)"
            guard rest.count >= 2 else { return .failure(UsageError(ruleUsage)) }
            switch rest[0] {
            case "remove":
                guard rest.count == 2 else { return .failure(UsageError(ruleUsage)) }
                return app(rest[1]).map { Invocation(command: .removeRule(app: $0)) }
            case "set":
                var mode = "follow"
                var enforce = "ask"
                var sawMode = false
                var sawEnforce = false
                for token in rest.dropFirst(2) {
                    switch token {
                    case "--auto", "--ask":
                        guard !sawEnforce else { return .failure(UsageError(ruleUsage)) }
                        sawEnforce = true
                        enforce = String(token.dropFirst(2))
                    default:
                        guard !sawMode else { return .failure(UsageError(ruleUsage)) }
                        sawMode = true
                        if token == "follow" || token == "real" || ZoneCatalog.isWellFormed(token) {
                            mode = token
                        } else {
                            let notAZone = say("既不是模式也不是时区：“\(token)”", "not a mode or a zone: '\(token)'") + "\n" + ruleUsage
                            switch place(token, in: places, otherwise: notAZone, language: language) {
                            case .success(let zone): mode = zone
                            case .failure(let error): return .failure(error)
                            }
                        }
                    }
                }
                return app(rest[1]).map { Invocation(command: .setRule(app: $0, mode: mode, enforce: enforce)) }
            default:
                return .failure(UsageError(ruleUsage))
            }
        case "update":
            // One of three words, or none: nothing here can name a version, an address or a file.
            if rest.isEmpty { return .success(Invocation(command: .update(.status))) }
            guard rest.count == 1, let verb = UpdateVerb(rawValue: rest[0]) else {
                return .failure(UsageError(Strings.text(.updCliUsage, language)))
            }
            return .success(Invocation(command: .update(verb)))
        case "enable": return noArguments(.setEnabled(true))
        case "disable": return noArguments(.setEnabled(false))
        case "autostart":
            guard rest == ["on"] || rest == ["off"] else { return .failure(UsageError(use + "zonecloak autostart on | off")) }
            return .success(Invocation(command: .setStartAtLogin(rest == ["on"])))
        case "restore":
            // --wait is accepted for scripts written against the documented form; restore always waits.
            guard rest.isEmpty || rest == ["--wait"] else { return .failure(UsageError(use + "zonecloak restore")) }
            return .success(Invocation(command: .restore))
        case "quit":
            guard rest.isEmpty || rest == ["--handover"] else { return .failure(UsageError(use + "zonecloak quit")) }
            return .success(Invocation(command: .quit(handover: rest == ["--handover"])))
        case "version", "--version", "-v": return noArguments(.version)

        case "relaunch":
            guard rest.count == 1 else { return .failure(UsageError(use + "zonecloak relaunch \(appWord) | --all")) }
            if rest[0] == "--all" { return .success(Invocation(command: .relaunchAll)) }
            return app(rest[0]).map { Invocation(command: .relaunch(app: $0)) }

        case "cancel":
            guard rest.count == 1 else { return .failure(UsageError(use + "zonecloak cancel \(appWord)")) }
            return app(rest[0]).map { Invocation(command: .cancel(app: $0)) }
        case "resume":
            guard rest.count == 1 else { return .failure(UsageError(use + "zonecloak resume \(appWord)")) }
            return app(rest[0]).map { Invocation(command: .resume(app: $0)) }

        case "open":
            let openUsage = use + say("zonecloak open <应用> [网址…] [--restart]", "zonecloak open <app> [url...] [--restart]")
            var positional: [String] = []
            var restart = false
            for token in rest {
                if token == "--restart" {
                    restart = true
                } else if token.hasPrefix("-") {
                    return .failure(UsageError(say("不认识的选项“\(token)”", "unknown option '\(token)'") + "\n" + openUsage))
                } else {
                    positional.append(token)
                }
            }
            guard let first = positional.first else { return .failure(UsageError(openUsage)) }
            let urls = Array(positional.dropFirst())
            if let bad = urls.first(where: { !CLIProtocol.isAllowedURL($0) }) {
                return fail("不是网址：“\(bad)”", "not a web address: '\(bad)'")
            }
            return app(first).flatMap { bundle in
                let command = CLICommand.open(app: bundle, urls: urls, restart: restart)
                do {
                    try CLIProtocol.check(command)
                    // Each address may be within its limit and the request as a whole still too
                    // large to be sent; that is found here, not when the app seems not to answer.
                    // (With a time stamp as wide as a real one: the request that is sent carries the time of day.)
                    _ = try CLIProtocol.encode(CLIRequest(id: "00000000-0000-0000-0000-000000000000",
                                                          createdAt: CLIProtocol.widestTimestamp, command: command))
                } catch {
                    return fail("网址太多或太长", "too many or too long addresses")
                }
                return .success(Invocation(command: command))
            }

        case "show":
            let showUsage = use + "zonecloak show [" + WindowPage.allCases.map(\.rawValue).joined(separator: "|") + "]"
            guard rest.count <= 1 else { return .failure(UsageError(showUsage)) }
            if let page = rest.first, WindowPage(rawValue: page) == nil { return .failure(UsageError(showUsage)) }
            return .success(Invocation(command: .showWindow(page: rest.first)))

        case "debug":
            // For the test scripts; not in the overview and not translated.
            let debugUsage = "usage: zonecloak debug show-menu [--hold N] | window [--page P] [--sample S] [--lang zh|en] [--dark] [--close]"
                + " | dump [--page P] [--sample S] [--lang zh|en] | about [--lang zh|en] [--dark] [--close]"
                + " | press <control> | session-ending | session-resumed"
            guard let what = rest.first else { return .failure(UsageError(debugUsage)) }
            switch what {
            case "window", "dump":
                var page: String?
                var sample: String?
                var lang: String?
                var dark = false
                var close = false
                var index = 1
                while index < rest.count {
                    let token = rest[index]
                    let value: String? = index + 1 < rest.count ? rest[index + 1] : nil
                    switch token {
                    case "--page":
                        guard page == nil, let value = value, WindowPage(rawValue: value) != nil else { return .failure(UsageError(debugUsage)) }
                        page = value
                        index += 2
                    case "--sample":
                        guard sample == nil, let value = value, WindowSamples.names.contains(value) else { return .failure(UsageError(debugUsage)) }
                        sample = value
                        index += 2
                    case "--lang":
                        guard lang == nil, let value = value, WindowLanguageName.all[value] != nil else { return .failure(UsageError(debugUsage)) }
                        lang = value
                        index += 2
                    case "--dark" where what == "window" && !dark:
                        dark = true
                        index += 1
                    case "--close" where what == "window" && !close:
                        close = true
                        index += 1
                    default:
                        return .failure(UsageError(debugUsage))
                    }
                }
                if what == "dump" { return .success(Invocation(command: .debugDump(page: page, sample: sample, language: lang))) }
                return .success(Invocation(command: .debugWindow(page: page, sample: sample, language: lang, dark: dark, close: close)))
            case "about":
                // The About window (0.4.2): a language and an appearance, nothing else.
                var lang: String?
                var dark = false
                var close = false
                var index = 1
                while index < rest.count {
                    let token = rest[index]
                    if token == "--lang", lang == nil, index + 1 < rest.count, WindowLanguageName.all[rest[index + 1]] != nil {
                        lang = rest[index + 1]
                        index += 2
                    } else if token == "--dark", !dark {
                        dark = true
                        index += 1
                    } else if token == "--close", !close {
                        close = true
                        index += 1
                    } else {
                        return .failure(UsageError(debugUsage))
                    }
                }
                return .success(Invocation(command: .debugAbout(language: lang, dark: dark, close: close)))
            case "session-ending", "session-resumed":
                guard rest.count == 1 else { return .failure(UsageError("usage: zonecloak debug \(what)")) }
                return .success(Invocation(command: .debugSession(ending: what == "session-ending")))
            case "press":
                guard rest.count == 2, CLIProtocol.isControlIdentifier(rest[1]) else { return .failure(UsageError("usage: zonecloak debug press <control>")) }
                return .success(Invocation(command: .debugPress(control: rest[1])))
            case "show-menu":
                var hold = 3.0
                if rest.count == 3, rest[1] == "--hold", let value = Double(rest[2]), value >= 0, value <= 60 {
                    hold = value
                } else if rest.count != 1 {
                    return .failure(UsageError("usage: zonecloak debug show-menu [--hold N]"))
                }
                return .success(Invocation(command: .debugShowMenu(holdSeconds: hold)))
            default:
                return .failure(UsageError("unknown debug command '\(what)'"))
            }

        case "help", "--help", "-h":
            return .failure(UsageError(usage(language)))
        default:
            return .failure(UsageError(say("不认识的命令“\(name)”", "unknown command '\(name)'") + "\n\n" + usage(language)))
        }
    }
}
