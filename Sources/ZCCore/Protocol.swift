import Foundation

// The protocol between the `zonecloak` command-line front end and the running app.
//
// Only the app writes configuration and state. The command line drops a request file into
// `inbox/` and waits for the answer in `outbox/`. Requests are a closed set with a fixed shape:
// no request can name a preference domain, a key, an endpoint or a file path, so what another
// process of the same user can make the app do through this channel is exactly this list.

/// Everything the command line can ask the app to do.
public enum CLICommand: Equatable, Sendable {
    /// What each managed app is running with; `json` asks for the machine-readable snapshot.
    case status(json: Bool)
    /// The self-check. `session` adds the test of session-wide variables (it sets one for a few
    /// seconds); `browsers` adds a throw-away instance of each supported browser.
    case doctor(session: Bool, browsers: Bool)
    /// The environment check: what this Mac shows to other apps around the VPN. Read-only; the
    /// answer holds conclusions, never zone names, cities or addresses.
    case environment(json: Bool)
    /// The zone that "follow" rules use.
    case setZone(ZoneID)
    /// Adds or replaces the rule of one app. `mode` is "follow", "real" or a zone; `enforce` is "auto" or "ask".
    case setRule(app: BundleID, mode: String, enforce: String)
    case removeRule(app: BundleID)
    /// Whether the tool registers itself to start with the login session.
    case setStartAtLogin(Bool)
    /// Start an app with its zone, or hand URLs to it. With `restart`, an instance running in the wrong zone is restarted first.
    /// There is deliberately no way to pass arguments on to the app: they could carry paths and
    /// endpoints, and would be replayed on every later restart.
    case open(app: BundleID, urls: [String], restart: Bool)
    case relaunch(app: BundleID)
    case relaunchAll
    /// Stop waiting for an app to quit; it is not reopened by the tool.
    case cancel(app: BundleID)
    /// Allow automatic repair again for an app that was paused by the loop guard.
    case resume(app: BundleID)
    /// Undo every external change the tool made.
    case restore
    case setEnabled(Bool)
    /// Quit the app. `handover` is set by the installer: the next copy takes over, so nothing is revoked.
    case quit(handover: Bool)
    case version
    /// Bring the main window to the screen, on the page named (the one it showed last otherwise).
    case showWindow(page: String?)
    case debugShowMenu(holdSeconds: Double)
    /// For the test scripts: show the window (or close it), optionally with a named sample in
    /// place of the real state, in one language and appearance. The answer describes what is on
    /// the screen.
    case debugWindow(page: String?, sample: String?, language: String?, dark: Bool, close: Bool)
    /// For the test scripts: show the About window (or close it) in one language and appearance
    /// (0.4.2). The answer describes what is on the screen, as for `debugWindow`.
    case debugAbout(language: String?, dark: Bool, close: Bool)
    /// For the test scripts: the text of a page as the window would show it.
    case debugDump(page: String?, sample: String?, language: String?)
    /// For the test scripts: what a click on the control with this identifier does.
    case debugPress(control: String)
    /// For the test scripts: what the agent does when the system announces that the user's session
    /// ends (`ending`, as `willPowerOffNotification`), or that it goes on after all.
    case debugSession(ending: Bool)
    /// Updates (0.4.0): look at the channel now, install the release that is waiting, or say how
    /// things stand. One of three words and nothing else: no version, no address and no file can
    /// be named, so what is fetched and installed is only ever what the agent derives itself.
    case update(UpdateVerb)
}

public struct CLIRequest: Equatable, Sendable {
    public var id: String
    public var createdAt: Timestamp
    public var command: CLICommand

    public init(id: String, createdAt: Timestamp, command: CLICommand) {
        self.id = id
        self.createdAt = createdAt
        self.command = command
    }
}

public struct CLIResponse: Equatable, Codable, Sendable {
    public var id: String
    public var exitCode: Int32
    public var output: String

    public init(id: String, exitCode: Int32, output: String) {
        self.id = id
        self.exitCode = exitCode
        self.output = output
    }
}

/// Exit codes of the command line, shared by both sides.
public enum CLIExit {
    public static let ok: Int32 = 0
    public static let error: Int32 = 1
    public static let usage: Int32 = 2
    /// The app did not answer in time.
    public static let timeout: Int32 = 3
    /// The app refused, for example because an instance is running in the wrong zone and `--restart` was not given.
    public static let refused: Int32 = 4
    /// The app to restart did not quit in time.
    public static let didNotQuit: Int32 = 5
    /// Restore finished but left conflicts behind.
    public static let conflicts: Int32 = 6
}

public enum ProtocolError: Error, Equatable, Sendable {
    case tooLarge
    case malformed(String)
    case unknownCommand(String)
    case invalid(String)
    case stale
}

public enum CLIProtocol {
    /// A request file larger than this is dropped unread.
    public static let maxRequestBytes = 4096
    /// A time stamp that takes as many characters in a request as any real one can (ten digits,
    /// the point, seven more): for checking beforehand whether a request will fit. Below 2^31,
    /// where a Double still has seven decimals; a larger number is written with fewer.
    public static let widestTimestamp: Timestamp = 1_999_999_999.999_999_8
    /// Requests older than this when the app reads them are dropped: nobody is waiting for them any more.
    public static let maxAgeSeconds: Double = 60
    public static let maxURLs = 16
    public static let maxURLLength = 2048

    // MARK: File names

    /// Request and response files are named after the request id, which is a UUID.
    public static func fileName(for id: String) -> String { id + ".json" }

    /// Whether a file name in the inbox can be a request at all. Anything else is ignored, never parsed.
    public static func isRequestFileName(_ name: String) -> Bool {
        guard name.hasSuffix(".json") else { return false }
        return isUUID(String(name.dropLast(5)))
    }

    static func isUUID(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.count) == [8, 4, 4, 4, 12] else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            scalar == "-" || (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 70) || (scalar.value >= 97 && scalar.value <= 102)
        }
    }

    // MARK: Field validation

    /// A bundle identifier: letters, digits, dots and hyphens, at least one dot, no path characters.
    public static func isBundleIdentifier(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 255, text.contains("."), !text.hasPrefix("."), !text.hasSuffix(".") else { return false }
        guard !text.contains("..") else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            scalar == "." || scalar == "-" || (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122)
        }
    }

    /// Only web addresses may be handed to an app through this channel.
    public static func isAllowedURL(_ text: String) -> Bool {
        guard text.count <= maxURLLength else { return false }
        let lower = text.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return false }
        guard !text.unicodeScalars.contains(where: { $0.value < 0x21 || $0.value == 0x7f }) else { return false }
        guard let url = URL(string: text), let host = url.host, !host.isEmpty else { return false }
        return true
    }

    /// The identifier of a control in the window: a short name without spaces or path characters.
    public static func isControlIdentifier(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 120 else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            scalar == "." || scalar == "-" || scalar == "_" || scalar == ":" || (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122)
        }
    }

    private static func checkWindow(page: String?, sample: String? = nil, language: String? = nil) throws {
        if let page = page, WindowPage(rawValue: page) == nil { throw ProtocolError.invalid("page") }
        if let sample = sample, !WindowSamples.names.contains(sample) { throw ProtocolError.invalid("sample") }
        if let language = language, WindowLanguageName.all[language] == nil { throw ProtocolError.invalid("language") }
    }

    static func check(_ command: CLICommand) throws {
        switch command {
        case .showWindow(let page):
            try checkWindow(page: page)
        case .debugWindow(let page, let sample, let language, _, _):
            try checkWindow(page: page, sample: sample, language: language)
        case .debugAbout(let language, _, _):
            try checkWindow(page: nil, language: language)
        case .debugDump(let page, let sample, let language):
            try checkWindow(page: page, sample: sample, language: language)
        case .debugPress(let control):
            guard isControlIdentifier(control) else { throw ProtocolError.invalid("control") }
        case .debugSession:
            break
        case .open(let app, let urls, _):
            guard isBundleIdentifier(app) else { throw ProtocolError.invalid("app") }
            guard urls.count <= maxURLs, urls.allSatisfy(isAllowedURL) else { throw ProtocolError.invalid("urls") }
        case .relaunch(let app), .removeRule(let app), .cancel(let app), .resume(let app):
            guard isBundleIdentifier(app) else { throw ProtocolError.invalid("app") }
        case .setZone(let zone):
            guard ZoneCatalog.isWellFormed(zone) else { throw ProtocolError.invalid("zone") }
        case .setRule(let app, let mode, let enforce):
            guard isBundleIdentifier(app) else { throw ProtocolError.invalid("app") }
            guard mode == "follow" || mode == "real" || ZoneCatalog.isWellFormed(mode) else { throw ProtocolError.invalid("mode") }
            guard enforce == "auto" || enforce == "ask" else { throw ProtocolError.invalid("enforce") }
        case .debugShowMenu(let hold):
            guard hold.isFinite, hold >= 0, hold <= 60 else { throw ProtocolError.invalid("holdSeconds") }
        case .status, .doctor, .environment, .relaunchAll, .restore, .setEnabled, .setStartAtLogin, .quit, .version, .update:
            break
        }
    }

    // MARK: Encoding

    public static func encode(_ request: CLIRequest) throws -> Data {
        try check(request.command)
        var object: [String: Any] = ["id": request.id, "createdAt": request.createdAt]
        switch request.command {
        case .status(let json):
            object["command"] = "status"
            object["json"] = json
        case .doctor(let session, let browsers):
            object["command"] = "doctor"
            object["session"] = session
            object["browsers"] = browsers
        case .environment(let json):
            object["command"] = "environment"
            object["json"] = json
        case .setZone(let zone):
            object["command"] = "setZone"
            object["zone"] = zone
        case .setRule(let app, let mode, let enforce):
            object["command"] = "setRule"
            object["app"] = app
            object["mode"] = mode
            object["enforce"] = enforce
        case .removeRule(let app):
            object["command"] = "removeRule"
            object["app"] = app
        case .open(let app, let urls, let restart):
            object["command"] = "open"
            object["app"] = app
            object["urls"] = urls
            object["restart"] = restart
        case .relaunch(let app):
            object["command"] = "relaunch"
            object["app"] = app
        case .cancel(let app):
            object["command"] = "cancel"
            object["app"] = app
        case .resume(let app):
            object["command"] = "resume"
            object["app"] = app
        case .relaunchAll: object["command"] = "relaunchAll"
        case .restore: object["command"] = "restore"
        case .setEnabled(let on):
            object["command"] = "setEnabled"
            object["enabled"] = on
        case .setStartAtLogin(let on):
            object["command"] = "setStartAtLogin"
            object["enabled"] = on
        case .quit(let handover):
            object["command"] = "quit"
            object["handover"] = handover
        case .version: object["command"] = "version"
        case .debugShowMenu(let hold):
            object["command"] = "debugShowMenu"
            object["holdSeconds"] = hold
        case .showWindow(let page):
            object["command"] = "showWindow"
            if let page = page { object["page"] = page }
        case .debugWindow(let page, let sample, let language, let dark, let close):
            object["command"] = "debugWindow"
            if let page = page { object["page"] = page }
            if let sample = sample { object["sample"] = sample }
            if let language = language { object["language"] = language }
            object["dark"] = dark
            object["close"] = close
        case .debugAbout(let language, let dark, let close):
            object["command"] = "debugAbout"
            if let language = language { object["language"] = language }
            object["dark"] = dark
            object["close"] = close
        case .debugDump(let page, let sample, let language):
            object["command"] = "debugDump"
            if let page = page { object["page"] = page }
            if let sample = sample { object["sample"] = sample }
            if let language = language { object["language"] = language }
        case .debugPress(let control):
            object["command"] = "debugPress"
            object["control"] = control
        case .debugSession(let ending):
            object["command"] = "debugSession"
            object["ending"] = ending
        case .update(let verb):
            object["command"] = "update"
            object["verb"] = verb.rawValue
        }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        guard data.count <= maxRequestBytes else { throw ProtocolError.tooLarge }
        return data
    }

    /// The request as it appears on disk. Decoding it with `JSONDecoder` is what makes the types
    /// strict: a number is not accepted where a boolean is expected, and the other way round.
    private struct Wire: Decodable {
        var id: String
        var createdAt: Double
        var command: String
        var app: String?
        var urls: [String]?
        var restart: Bool?
        var enabled: Bool?
        var handover: Bool?
        var holdSeconds: Double?
        var json: Bool?
        var session: Bool?
        var browsers: Bool?
        var zone: String?
        var mode: String?
        var enforce: String?
        var page: String?
        var sample: String?
        var language: String?
        var dark: Bool?
        var close: Bool?
        var control: String?
        var ending: Bool?
        var verb: String?
    }

    /// Strict decoding: the size limit, a known command, exactly the fields that command has, valid
    /// values, and not older than `maxAgeSeconds`. Anything else is an error; nothing is guessed.
    public static func decode(_ data: Data, now: Timestamp) throws -> CLIRequest {
        guard data.count <= maxRequestBytes else { throw ProtocolError.tooLarge }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ProtocolError.malformed("not a JSON object")
        }
        let wire: Wire
        do {
            wire = try JSONDecoder().decode(Wire.self, from: data)
        } catch {
            throw ProtocolError.malformed("wrong field type or missing field")
        }
        guard isUUID(wire.id) else { throw ProtocolError.malformed("id") }
        guard wire.createdAt.isFinite else { throw ProtocolError.malformed("createdAt") }

        func only(_ extra: String...) throws {
            let allowed = Set(["id", "createdAt", "command"] + extra)
            if let stray = object.keys.sorted().first(where: { !allowed.contains($0) }) {
                throw ProtocolError.malformed("unexpected field \(stray)")
            }
        }
        func need<T>(_ value: T?, _ name: String) throws -> T {
            guard let value = value else { throw ProtocolError.malformed(name) }
            return value
        }

        let command: CLICommand
        switch wire.command {
        case "status":
            try only("json")
            command = .status(json: try need(wire.json, "json"))
        case "doctor":
            try only("session", "browsers")
            command = .doctor(session: try need(wire.session, "session"), browsers: try need(wire.browsers, "browsers"))
        case "environment":
            try only("json")
            command = .environment(json: try need(wire.json, "json"))
        case "setZone":
            try only("zone")
            command = .setZone(try need(wire.zone, "zone"))
        case "setRule":
            try only("app", "mode", "enforce")
            command = .setRule(app: try need(wire.app, "app"), mode: try need(wire.mode, "mode"),
                               enforce: try need(wire.enforce, "enforce"))
        case "removeRule":
            try only("app")
            command = .removeRule(app: try need(wire.app, "app"))
        case "open":
            try only("app", "urls", "restart")
            command = .open(app: try need(wire.app, "app"), urls: try need(wire.urls, "urls"),
                            restart: try need(wire.restart, "restart"))
        case "relaunch":
            try only("app")
            command = .relaunch(app: try need(wire.app, "app"))
        case "cancel":
            try only("app")
            command = .cancel(app: try need(wire.app, "app"))
        case "resume":
            try only("app")
            command = .resume(app: try need(wire.app, "app"))
        case "relaunchAll": try only(); command = .relaunchAll
        case "restore": try only(); command = .restore
        case "setEnabled":
            try only("enabled")
            command = .setEnabled(try need(wire.enabled, "enabled"))
        case "setStartAtLogin":
            try only("enabled")
            command = .setStartAtLogin(try need(wire.enabled, "enabled"))
        case "quit":
            try only("handover")
            command = .quit(handover: try need(wire.handover, "handover"))
        case "version": try only(); command = .version
        case "debugShowMenu":
            try only("holdSeconds")
            command = .debugShowMenu(holdSeconds: try need(wire.holdSeconds, "holdSeconds"))
        case "showWindow":
            try only("page")
            command = .showWindow(page: wire.page)
        case "debugWindow":
            try only("page", "sample", "language", "dark", "close")
            command = .debugWindow(page: wire.page, sample: wire.sample, language: wire.language,
                                   dark: try need(wire.dark, "dark"), close: try need(wire.close, "close"))
        case "debugAbout":
            try only("language", "dark", "close")
            command = .debugAbout(language: wire.language, dark: try need(wire.dark, "dark"), close: try need(wire.close, "close"))
        case "debugDump":
            try only("page", "sample", "language")
            command = .debugDump(page: wire.page, sample: wire.sample, language: wire.language)
        case "debugPress":
            try only("control")
            command = .debugPress(control: try need(wire.control, "control"))
        case "debugSession":
            try only("ending")
            command = .debugSession(ending: try need(wire.ending, "ending"))
        case "update":
            try only("verb")
            guard let verb = UpdateVerb(rawValue: try need(wire.verb, "verb")) else { throw ProtocolError.invalid("verb") }
            command = .update(verb)
        default:
            throw ProtocolError.unknownCommand(wire.command)
        }
        try check(command)
        guard now - wire.createdAt <= maxAgeSeconds, wire.createdAt - now <= maxAgeSeconds else { throw ProtocolError.stale }
        return CLIRequest(id: wire.id, createdAt: wire.createdAt, command: command)
    }
}
