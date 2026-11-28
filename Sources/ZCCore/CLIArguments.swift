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

    public static let usage = """
    usage: zonecloak <command>

      status [--json]                 what each managed app is running with
      zone <Region/City>              the zone that "follow" rules use, for example Asia/Tokyo
      rule set <app> [follow|real|<Region/City>] [--auto|--ask]
                                      manage an app: follow the zone above (default), keep the real
                                      zone, or always use one zone; --auto restarts it once by itself
                                      when it was started outside ZoneCloak (default: only say so)
      rule remove <app>               stop managing an app
      doctor [--session] [--browsers] run the self-check and print the report; --session also tests
                                      session-wide variables, --browsers starts a throw-away
                                      instance of each supported browser
      open <app> [url...] [--restart]
                                      start an app with its zone, or hand it web addresses;
                                      --restart first restarts an instance that runs in the wrong zone
      relaunch <app> | --all          restart apps that need it
      cancel <app>                    stop waiting for an app to quit (it is then not reopened)
      resume <app>                    allow automatic repair again after it was paused
      enable | disable                the master switch
      autostart on | off              start ZoneCloak with the login session
      restore                         undo every change ZoneCloak made outside itself
      quit                            quit ZoneCloak
      version

    <app> is a bundle identifier (com.google.Chrome), the path of an app, or one of:
    chrome, edge, firefox, safari.
    """

    /// Short names for the apps people type most.
    public static let aliases: [String: BundleID] = [
        "chrome": "com.google.Chrome",
        "edge": "com.microsoft.edgemac",
        "firefox": "org.mozilla.firefox",
        "safari": "com.apple.Safari",
    ]

    /// - Parameter resolveApp: turns something that is neither an alias nor a bundle identifier
    ///   (an app path, a display name) into a bundle identifier. Done by the macOS front end.
    public static func parse(_ arguments: [String], resolveApp: (String) -> BundleID? = { _ in nil }) -> Result<Invocation, UsageError> {
        guard let name = arguments.first else { return .failure(UsageError(usage)) }
        let rest = Array(arguments.dropFirst())

        func noArguments(_ command: CLICommand) -> Result<Invocation, UsageError> {
            rest.isEmpty ? .success(Invocation(command: command)) : .failure(UsageError("'\(name)' takes no arguments"))
        }
        func app(_ token: String) -> Result<BundleID, UsageError> {
            if let known = aliases[token.lowercased()] { return .success(known) }
            if CLIProtocol.isBundleIdentifier(token), !token.hasSuffix(".app") { return .success(token) }
            if let resolved = resolveApp(token), CLIProtocol.isBundleIdentifier(resolved) { return .success(resolved) }
            return .failure(UsageError("unknown app '\(token)'"))
        }

        switch name {
        case "status":
            guard rest.isEmpty || rest == ["--json"] else { return .failure(UsageError("usage: zonecloak status [--json]")) }
            return .success(Invocation(command: .status(json: rest == ["--json"])))
        case "doctor":
            guard Set(rest).isSubset(of: ["--session", "--browsers"]), Set(rest).count == rest.count else {
                return .failure(UsageError("usage: zonecloak doctor [--session] [--browsers]"))
            }
            return .success(Invocation(command: .doctor(session: rest.contains("--session"), browsers: rest.contains("--browsers"))))
        case "zone":
            guard rest.count == 1, ZoneCatalog.isWellFormed(rest[0]) else {
                return .failure(UsageError("usage: zonecloak zone <Region/City>, for example: zonecloak zone Asia/Tokyo"))
            }
            return .success(Invocation(command: .setZone(rest[0])))
        case "rule":
            let ruleUsage = "usage: zonecloak rule set <app> [follow|real|<Region/City>] [--auto|--ask]\n       zonecloak rule remove <app>"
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
                        guard !sawMode, token == "follow" || token == "real" || ZoneCatalog.isWellFormed(token) else {
                            return .failure(UsageError("not a mode or a zone: '\(token)'\n" + ruleUsage))
                        }
                        sawMode = true
                        mode = token
                    }
                }
                return app(rest[1]).map { Invocation(command: .setRule(app: $0, mode: mode, enforce: enforce)) }
            default:
                return .failure(UsageError(ruleUsage))
            }
        case "enable": return noArguments(.setEnabled(true))
        case "disable": return noArguments(.setEnabled(false))
        case "autostart":
            guard rest == ["on"] || rest == ["off"] else { return .failure(UsageError("usage: zonecloak autostart on | off")) }
            return .success(Invocation(command: .setStartAtLogin(rest == ["on"])))
        case "restore":
            // --wait is accepted for scripts written against the documented form; restore always waits.
            guard rest.isEmpty || rest == ["--wait"] else { return .failure(UsageError("usage: zonecloak restore")) }
            return .success(Invocation(command: .restore))
        case "quit":
            guard rest.isEmpty || rest == ["--handover"] else { return .failure(UsageError("usage: zonecloak quit")) }
            return .success(Invocation(command: .quit(handover: rest == ["--handover"])))
        case "version", "--version", "-v": return noArguments(.version)

        case "relaunch":
            guard rest.count == 1 else { return .failure(UsageError("usage: zonecloak relaunch <app> | --all")) }
            if rest[0] == "--all" { return .success(Invocation(command: .relaunchAll)) }
            return app(rest[0]).map { Invocation(command: .relaunch(app: $0)) }

        case "cancel":
            guard rest.count == 1 else { return .failure(UsageError("usage: zonecloak cancel <app>")) }
            return app(rest[0]).map { Invocation(command: .cancel(app: $0)) }
        case "resume":
            guard rest.count == 1 else { return .failure(UsageError("usage: zonecloak resume <app>")) }
            return app(rest[0]).map { Invocation(command: .resume(app: $0)) }

        case "open":
            let openUsage = "usage: zonecloak open <app> [url...] [--restart]"
            var positional: [String] = []
            var restart = false
            for token in rest {
                if token == "--restart" {
                    restart = true
                } else if token.hasPrefix("-") {
                    return .failure(UsageError("unknown option '\(token)'\n" + openUsage))
                } else {
                    positional.append(token)
                }
            }
            guard let first = positional.first else { return .failure(UsageError(openUsage)) }
            let urls = Array(positional.dropFirst())
            if let bad = urls.first(where: { !CLIProtocol.isAllowedURL($0) }) {
                return .failure(UsageError("not a web address: '\(bad)'"))
            }
            return app(first).flatMap { bundle in
                let command = CLICommand.open(app: bundle, urls: urls, restart: restart)
                do {
                    try CLIProtocol.check(command)
                } catch {
                    return .failure(UsageError("too many or too long addresses"))
                }
                return .success(Invocation(command: command))
            }

        case "debug":
            guard let what = rest.first else { return .failure(UsageError("usage: zonecloak debug show-menu [--hold N] | show-settings")) }
            switch what {
            case "show-settings":
                return rest.count == 1 ? .success(Invocation(command: .debugShowSettings)) : .failure(UsageError("'debug show-settings' takes no arguments"))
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
            return .failure(UsageError(usage))
        default:
            return .failure(UsageError("unknown command '\(name)'\n\n" + usage))
        }
    }
}
