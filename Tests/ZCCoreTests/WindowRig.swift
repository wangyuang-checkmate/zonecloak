import XCTest
@testable import ZCCore

/// The window model on top of the real service, clicked the way the window's driver clicks it:
/// `reduce` → effects → `Service.perform` → `received` → `build`. What a button says and what
/// then happens to an app are checked against each other here.
final class WindowRig {
    static let word = FakePlatform.word
    static let chrome = FakePlatform.chrome

    let root: URL
    let store: Store
    let platform = FakePlatform()
    let host = FakeHost()
    var service: Service!
    var ui = WindowUIState()
    var candidates: [AppCandidate] = []
    var language: Language
    let zones = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Europe/Berlin", "America/New_York"])
    var copied: [String] = []
    var answers: [(command: CLICommand, code: Int32, text: String)] = []

    init(language: Language = .en) throws {
        self.language = language
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-rig-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: root)
        try store.prepare()
        host.platform = platform
        let made = Service(store: store, platform: platform, host: host, catalog: zones, version: "0.2.0", language: language)
        platform.driver = made.driver
        service = made
        made.start()
        candidates = platform.installed.map { AppCandidate(bundleID: $0.key, name: platform.names[$0.key] ?? $0.key, path: $0.value) }
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    /// A zone chosen and a rule for Word, as the command line sets them.
    static func managed(enforce: String = "ask", language: Language = .en,
                        file: StaticString = #filePath, line: UInt = #line) throws -> WindowRig {
        let rig = try WindowRig(language: language)
        XCTAssertEqual(rig.cli(.setZone("Asia/Tokyo")).exitCode, 0, file: file, line: line)
        XCTAssertEqual(rig.cli(.setRule(app: word, mode: "follow", enforce: enforce)).exitCode, 0, file: file, line: line)
        return rig
    }

    var input: WindowInput { service.windowInput() }
    var content: WindowContent { WindowModel.build(input, candidates: candidates, zones: zones, ui: ui, language: language) }
    var text: String { content.render().joined(separator: "\n") }

    func click(_ action: WindowAction) {
        let effects = WindowModel.reduce(&ui, action, input: input, language: language)
        for effect in effects {
            switch effect {
            case .service(let command):
                service.perform(command) { [self] code, output in
                    answers.append((command, code, output))
                    WindowModel.received(&ui, exitCode: code, output: output, for: command)
                }
            case .copy(let text), .copyTransient(let text):
                copied.append(text)
            default:
                break
            }
        }
    }

    @discardableResult
    func press(_ id: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard let control = content.control(id) else {
            XCTFail("no control \(id) in:\n\(text)", file: file, line: line)
            return false
        }
        guard control.enabled else {
            XCTFail("control \(id) is disabled", file: file, line: line)
            return false
        }
        click(control.action)
        return true
    }

    /// A command as the command line sends it.
    func cli(_ command: CLICommand) -> CLIResponse {
        var got: CLIResponse?
        service.handle(CLIRequest(id: UUID().uuidString, createdAt: platform.clock, command: command)) { got = $0 }
        return got ?? CLIResponse(id: "", exitCode: -1, output: "(no answer yet)")
    }

    /// The zones Word's instances run with (`nil`: started without one).
    var wordZones: [ZoneID?] {
        platform.instances(WindowRig.word).map { instance in
            if case .readable(let tz, _) = instance.env { return tz }
            return "?"
        }
    }

    // MARK: States an app can be in

    enum Stage: String, CaseIterable {
        case notRunning, active, coldStart, terminating, waitingQuit, reopening, launching, launchOverdue, awaitingUser, paused
        case activePlusWrong, onlyExternal, staleNoRule, protectionOffNotRunning, protectionOffRunning
    }

    /// A rig with Word (rule: follow Asia/Tokyo) in the given state.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func at(_ stage: Stage, language: Language = .en, file: StaticString = #filePath, line: UInt = #line) throws -> WindowRig {
        let rig = try managed(enforce: stage == .paused ? "auto" : "ask", language: language, file: file, line: line)
        let platform = rig.platform
        switch stage {
        case .notRunning:
            break
        case .active:
            _ = rig.cli(.open(app: word, urls: [], restart: false))
            platform.advance(1)
        case .coldStart:
            platform.coldStart(word)
        case .terminating:
            platform.quitDelay = 5
            platform.coldStart(word)
            rig.service.perform(MenuCommand.relaunch(word))
        case .waitingQuit:
            platform.refusesQuit = [word]
            platform.coldStart(word)
            rig.service.perform(MenuCommand.relaunch(word))
            platform.advance(21)
        case .reopening:
            platform.coldStart(word)
            rig.service.perform(MenuCommand.relaunch(word))
            platform.advance(1)
        case .launching, .launchOverdue:
            platform.holdLaunches = true
            platform.coldStart(word)
            rig.service.perform(MenuCommand.relaunch(word))
            platform.advance(5)
            if stage == .launchOverdue { platform.advance(rig.service.driver.config.timing.launchTimeout + 5) }
        case .awaitingUser:
            platform.nextLaunchError = "cannot be opened"
            platform.coldStart(word)
            rig.service.perform(MenuCommand.relaunch(word))
            platform.advance(10)
        case .paused:
            // Cold starts one after the other until the tool stops restarting it by itself.
            for _ in 0..<4 {
                platform.coldStart(word)
                platform.advance(8)
                for instance in platform.instances(word) { platform.quit(instance.key) }
                platform.advance(1)
            }
            platform.coldStart(word)
            platform.advance(1)
        case .activePlusWrong:
            _ = rig.cli(.open(app: word, urls: [], restart: false))
            platform.advance(1)
            platform.coldStart(word)
        case .onlyExternal:
            platform.foreignStart(word)
            platform.foreignStart(word, args: ["--other"])
        case .staleNoRule:
            _ = rig.cli(.open(app: word, urls: [], restart: false))
            platform.advance(1)
            XCTAssertEqual(rig.cli(.removeRule(app: word)).exitCode, 0, file: file, line: line)
        case .protectionOffNotRunning:
            XCTAssertEqual(rig.cli(.setEnabled(false)).exitCode, 0, file: file, line: line)
        case .protectionOffRunning:
            _ = rig.cli(.open(app: word, urls: [], restart: false))
            platform.advance(1)
            XCTAssertEqual(rig.cli(.setEnabled(false)).exitCode, 0, file: file, line: line)
        }
        return rig
    }
}
