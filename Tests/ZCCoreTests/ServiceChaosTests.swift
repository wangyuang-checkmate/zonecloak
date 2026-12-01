import XCTest
@testable import ZCCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// A seeded random driver for the service (written by the review before the first prerelease): commands through the inbox
// and directly, clicks in the menu, the system's quit question (through the same stand-in for
// the app delegate that ServiceHardeningTests uses), logout announcements, the self-check's
// session variables, files that cannot be written, a state directory that disappears, and a
// tool that dies and starts again. Looks at the inbox nest (a menu held open, a message on the
// screen, a helper process being waited for). After every story the rules of DESIGN.md
// section 3 ("状态文件、对外改动与退出") are checked.

private struct RSDice {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x2545_F491_4F6C_DD1D &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ low: Int, _ high: Int) -> Int { low + Int(next() % UInt64(high - low + 1)) }
    mutating func real(_ low: Double, _ high: Double) -> Double { low + (high - low) * Double(next() % 1_000_000) / 1_000_000 }
    mutating func chance(_ p: Double) -> Bool { real(0, 1) < p }
    mutating func pick<T>(_ items: [T]) -> T { items[int(0, items.count - 1)] }
}

/// The host, with hooks: what is applied, when, and what the run loop does inside a call.
private final class RSProbeHost: ServiceHost {
    var external: [OwnedTarget: PlistValue] = [:]
    var failing: Set<OwnedTarget> = []
    var loginItemNeedsApproval = false
    weak var platform: FakePlatform?
    var onTerminate: (() -> Void)?
    var beforeApply: ((ManifestOp) -> Void)?
    var insideACall: ((String) -> Void)?
    var doctorCompletions: [(DoctorReport) -> Void] = []
    private(set) var terminated = 0
    private(set) var applied: [ManifestOp] = []
    /// What the tool put somewhere and has not taken back.
    private(set) var toolWrote: [OwnedTarget: PlistValue] = [:]
    /// The process is gone: nothing reaches the system any more.
    var dead = false

    let report = DoctorReport(toolVersion: "0.1.0", osVersion: "26.7.2", osBuild: "25G332", architecture: "arm64",
                              sip: .disabled, aboveTested: false, checks: [DoctorCheck(.launchZone, .pass)])

    func runDoctor(_ options: DoctorOptions, completion: @escaping (DoctorReport) -> Void) {
        // The real one waits for a helper process first (csrutil): the run loop runs.
        insideACall?("doctor")
        doctorCompletions.append(completion)
    }

    func environmentFacts(_ completion: @escaping (EnvironmentFacts) -> Void) { completion(EnvironmentFacts()) }

    func showMenu(holdSeconds: Double) { insideACall?("menu") }
    func showWindow(_ request: WindowRequest, completion: @escaping (String) -> Void) { completion("") }
    func windowText(_ request: WindowRequest) -> String { "" }
    func pressControl(_ id: String) -> String? { nil }

    func terminate() {
        terminated += 1
        onTerminate?()
    }

    /// Reading or writing a session variable is a helper process (launchctl) that is waited
    /// for with the run loop running. Off unless a story asks for it.
    var helperRunsTheRunLoop = false

    func read(_ target: OwnedTarget) -> PlistValue? {
        if helperRunsTheRunLoop, !dead, case .sessionEnv = target { insideACall?("launchctl getenv") }
        return external[target]
    }

    func apply(_ op: ManifestOp) -> Bool {
        guard !dead else { return false }
        guard !failing.contains(op.target) else { return false }
        beforeApply?(op)
        applied.append(op)
        switch op {
        case .write(let target, let value):
            external[target] = value
            toolWrote[target] = value
        case .restore(let target, let prior):
            external[target] = prior
            toolWrote[target] = nil
        }
        if helperRunsTheRunLoop, case .sessionEnv = op.target { insideACall?("launchctl setenv") }
        if op.target == .sessionEnv(name: "TZ") {
            var zone: ZoneID?
            if case .string(let value)? = external[op.target] { zone = value }
            platform?.sessionZone = zone
            platform?.driver?.send(.carrierChanged(zone.map { .sessionSet($0) } ?? .sessionUnset))
        }
        return true
    }

    func installedPath(of bundleID: BundleID) -> String? { platform?.installed[bundleID] }
}

private final class RSStory {
    var dice: RSDice
    let seed: UInt64
    let root: URL
    let store: Store
    let client: Store
    let platform = FakePlatform()
    let host = RSProbeHost()
    var service: Service!
    var gate = TerminationGate()
    var asked: [TerminationGate.Ending] = []
    var answers: [TerminationGate.Answer] = []

    /// Requests handed to `handle` directly: how often each was answered.
    var direct: [(id: String, what: String)] = []
    var replies: [String: Int] = [:]
    /// Requests put into the inbox.
    var posted: [(id: String, what: String)] = []
    var story: [String] = []
    var broken: [String] = []
    /// Things that hold by design only with a caveat; kept apart.
    var caveats: [String] = []
    var ended = false
    var directoryRemoved = false
    var directoryMadeAnew = false
    var writesWereBlocked = false
    var restoresFailed = false
    var depth = 0
    /// Calls of the service that are on the stack and take requests or answer one.
    var looksOnStack = 0
    var quitAsked = false

    let apps = [FakePlatform.chrome, FakePlatform.word]
    let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Europe/Berlin", "America/New_York"])
    let tz = OwnedTarget.sessionEnv(name: "TZ")
    let xpc = OwnedTarget.sessionEnv(name: "__XPC_TZ")

    init(seed: UInt64) throws {
        self.seed = seed
        dice = RSDice(seed: seed)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-rchaos-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: root)
        client = Store(home: root)
        try store.prepare()
        host.platform = platform
        guard store.beginAppStart(origin: .plain, now: { [platform] in platform.clock }) == .run else {
            throw Store.StoreError.cannotCreate("lock")
        }
        host.onTerminate = { [unowned self] in
            // The process is gone already (the question was answered "now" further up the
            // stack): what the code underneath still does is not seen by anybody.
            guard !self.ended else { return }
            let ending = self.gate.finished()
            self.asked.append(ending)
            self.note("host.terminate -> \(ending)")
            if ending != .nothing { self.processEnds("the service said that the process may end (\(ending))", byTheQuestion: false) }
        }
        host.beforeApply = { [unowned self] op in self.checkJournalFirst(op) }
        host.insideACall = { [unowned self] what in self.runLoopRuns(inside: what) }
        boot()
    }

    deinit {
        store.releaseLock()
        try? FileManager.default.removeItem(at: root)
    }

    var account: String { "\nseed \(seed)\n" + story.joined(separator: "\n") }

    func note(_ line: String) {
        story.append(String(repeating: "  ", count: depth + 1) + line)
    }

    func boot() {
        let made = Service(store: store, platform: platform, host: host, catalog: catalog, version: "0.1.0", language: .en)
        platform.driver = made.driver
        service = made
        made.onMessage = { [unowned self] _ in self.runLoopRuns(inside: "message") }
        made.start()
    }

    // MARK: Checks

    private func manifestOnDisk() -> Manifest? {
        guard let data = FileManager.default.contents(atPath: store.manifestURL.path) else { return nil }
        return try? StateCoding.decode(Manifest.self, from: data)
    }

    /// Journal first: when a value is written outside, the journal on disk already names it.
    private func checkJournalFirst(_ op: ManifestOp) {
        guard case .write(let target, let value) = op else { return }
        if manifestOnDisk()?.entry(for: target)?.ours != value {
            broken.append("\(target.displayName) was written while the journal on disk does not record it")
        }
    }

    /// The process is gone from here on. What holds at this moment is all that ever will.
    /// `byTheQuestion`: the system's question was answered "now" (and not: the service told the
    /// host that the process may end). Only then can a request be unanswered by design: the
    /// question came while a look at the inbox was on the stack (DESIGN.md: 直接回答“现在”).
    func processEnds(_ why: String, byTheQuestion: Bool) {
        guard !ended else {
            broken.append("the process was ended twice: \(why)")
            return
        }
        ended = true
        note("THE PROCESS ENDS: \(why)")
        let byDesign = byTheQuestion && looksOnStack > 0
        for item in direct {
            let count = replies[item.id] ?? 0
            if count == 0 {
                let line = "\(item.what) (handled directly) was never answered when the process ended"
                if byDesign {
                    caveats.append(line + " [its handling was still on the stack]")
                } else if !directOnStack.contains(item.id) {
                    broken.append(line)
                }
            }
        }
        if !directoryRemoved {
            for item in posted where !client.hasRequest(id: item.id) {
                if !FileManager.default.fileExists(atPath: client.outboxURL.appendingPathComponent(item.id + ".json").path) {
                    let line = "\(item.what) was taken from the inbox and not answered when the process ended"
                    if byDesign { caveats.append(line + " [inside a look]") } else { broken.append(line) }
                }
            }
        }
        if !restoresFailed {
            for target in [tz, xpc] where host.toolWrote[target] != nil && host.external[target] == host.toolWrote[target] {
                broken.append("\(target.displayName) is left in the login session when the process ends")
            }
        }
        if !directoryRemoved, !writesWereBlocked, host.toolWrote[.loginItem] != nil, host.external[.loginItem] == .bool(true),
           manifestOnDisk()?.entry(for: .loginItem) == nil {
            broken.append("the login item the tool registered has no journal entry when the process ends")
        }
        host.dead = true
    }

    func checkAfterwards() {
        for (id, count) in replies where count > 1 {
            broken.append("\(direct.first { $0.id == id }?.what ?? id) was answered \(count) times")
        }
        if host.terminated > 1 { broken.append("the host was told to end \(host.terminated) times") }
        if asked.filter({ $0 != .nothing }).count > 1 { broken.append("the system was asked to end the process more than once: \(asked)") }
        if directoryMadeAnew {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted()
            let files = names.filter { !["canary", "inbox", "logs", "outbox", "state.lock"].contains($0) }
            if !files.isEmpty { broken.append("written into the directory that was made anew: \(files)") }
            let answers = (try? FileManager.default.contentsOfDirectory(atPath: client.outboxURL.path)) ?? []
            if !answers.isEmpty { broken.append("answers written into the directory that was made anew: \(answers)") }
            for item in posted where !client.hasRequest(id: item.id) && postedAfterRemoval.contains(item.id) {
                broken.append("\(item.what), left for the next instance, was taken by the one that lost the directory")
            }
        }
    }

    var postedAfterRemoval: Set<String> = []

    // MARK: What can happen

    func randomCommand(allowQuit: Bool) -> CLICommand {
        let app = dice.pick(apps)
        var all: [CLICommand] = [
            .status(json: false), .setEnabled(dice.chance(0.5)), .setZone(dice.pick(["Asia/Tokyo", "Europe/Berlin"])),
            .setRule(app: app, mode: "follow", enforce: dice.pick(["auto", "ask"])), .removeRule(app: app),
            .setStartAtLogin(dice.chance(0.6)), .open(app: app, urls: [], restart: dice.chance(0.5)), .relaunch(app: app),
            .relaunch(app: app), .relaunchAll, .cancel(app: app), .resume(app: app), .doctor(session: dice.chance(0.5), browsers: false),
            .restore, .debugShowMenu(holdSeconds: 1), .open(app: app, urls: [], restart: true),
        ]
        if allowQuit { all.append(.quit(handover: dice.chance(0.3))) }
        return dice.pick(all)
    }

    func handleDirectly() {
        // In the app a command reaches `handle` only from a look at the inbox, and a look takes
        // nothing once the directory is gone.
        guard !directoryRemoved else { return look() }
        let command = randomCommand(allowQuit: dice.chance(0.3))
        let id = UUID().uuidString
        direct.append((id, "\(command)"))
        note("command, directly: \(command)")
        if case .quit = command { quitAsked = true }
        depth += 1
        looksOnStack += 1
        directOnStack.insert(id)
        service.handle(CLIRequest(id: id, createdAt: platform.clock, command: command)) { [unowned self] response in
            self.replies[id, default: 0] += 1
            self.note("answered \(response.exitCode): \(response.output.split(separator: "\n").first.map(String.init) ?? "")")
        }
        directOnStack.remove(id)
        looksOnStack -= 1
        depth -= 1
    }

    /// Commands handed to `handle` directly whose handling has not returned. In the app that
    /// is inside a look at the inbox, where the service holds the end of the process back; here
    /// it is not, so such a command says nothing about the service when the service ends things.
    var directOnStack: Set<String> = []

    func postAndLook() {
        for index in 0..<dice.int(1, 3) {
            let command = randomCommand(allowQuit: dice.chance(0.25))
            let request = CLIRequest(id: UUID().uuidString, createdAt: platform.clock + Double(index) * 0.001, command: command)
            // A command line makes the directory anew when it is gone.
            if directoryRemoved {
                try? client.prepare()
                directoryMadeAnew = true
            }
            guard (try? client.submit(request)) != nil else { continue }
            posted.append((request.id, "\(command)"))
            if directoryRemoved { postedAfterRemoval.insert(request.id) }
            if case .quit = command, !directoryRemoved { quitAsked = true }
            note("command, into the inbox: \(command)")
        }
        look()
    }

    func look() {
        note("a look at the inbox")
        depth += 1
        looksOnStack += 1
        service.pollInbox()
        looksOnStack -= 1
        depth -= 1
    }

    func click() {
        let app = dice.pick(apps)
        var all: [MenuCommand] = [.toggleEnabled, .relaunch(app), .cancelRelaunch(app), .launch(app), .relaunchAll,
                                  .toggleStartAtLogin, .restoreAll, .relaunch(app)]
        if dice.chance(0.2) { all.append(.quit) }
        let command = dice.pick(all)
        note("click: \(command)")
        if command == .quit { quitAsked = true }
        depth += 1
        service.perform(command)
        depth -= 1
    }

    func timePasses() {
        let seconds = dice.pick([0.2, 1, 1, 3, 3, 6, 21, 35, 70])
        note("\(seconds) s pass")
        depth += 1
        var left = seconds
        while left > 0, !ended {
            let step = min(left, 1)
            platform.advance(step)
            if service.hasWaiters { service.tick() }
            left -= step
        }
        depth -= 1
    }

    func machine() {
        let app = dice.pick(apps)
        switch dice.int(0, 6) {
        case 0, 1:
            note("\(app) is started by the user")
            platform.coldStart(app, tz: dice.chance(0.3) ? "Asia/Tokyo" : nil)
        case 2:
            if let running = platform.instances(app).first {
                note("\(app) is quit by the user")
                platform.quit(running.key)
            }
        case 3:
            platform.holdLaunches.toggle()
            note("launches are held back: \(platform.holdLaunches)")
            if !platform.holdLaunches { platform.completeHeldLaunches() }
        case 4:
            if platform.refusesQuit.contains(app) { platform.refusesQuit.remove(app) } else { platform.refusesQuit.insert(app) }
            note("\(app) refuses to quit: \(platform.refusesQuit.contains(app))")
        case 5:
            platform.quitDelay = dice.pick([0.5, 2, 8, 25])
            note("apps take \(platform.quitDelay) s to quit")
        default:
            note("held launches complete")
            platform.completeHeldLaunches()
        }
    }

    func selfCheck() {
        switch dice.int(0, 3) {
        case 0, 1:
            let zone = dice.pick(["Europe/Berlin", "America/New_York"])
            let outcome = service.beginSessionProbe(zone)
            note("the self-check puts \(zone) into the session: \(outcome)")
        case 2:
            note("the self-check takes its variables back")
            service.endSessionProbe()
        default:
            let waiting = host.doctorCompletions
            host.doctorCompletions = []
            note("the self-check answers (\(waiting.count))")
            for completion in waiting { completion(host.report) }
        }
    }

    /// The system's question, as AppDelegate.applicationShouldTerminate answers it.
    func systemAsks(logout: Bool) {
        // The system does not ask again while its question is being answered.
        guard !gate.deciding else { return }
        note(logout ? "the system asks whether the process may end (logout)" : "the system asks whether the process may end")
        quitAsked = true
        let answer: TerminationGate.Answer
        if gate.mayTerminate {
            answer = .now
        } else {
            gate.beginDeciding()
            depth += 1
            if logout {
                service.quitForLogout()
                answer = gate.decide(quitFinished: true)
            } else {
                service.beginQuit(handover: false, completion: {})
                answer = gate.decide(quitFinished: service.quitFinished)
            }
            depth -= 1
        }
        answers.append(answer)
        note("the answer is \(answer)")
        if answer == .now, !ended { processEnds("the question was answered \"now\"", byTheQuestion: true) }
    }

    func filesAndDirectory() {
        switch dice.int(0, 5) {
        case 0:
            let url = dice.pick([store.stateURL, store.manifestURL, store.configURL])
            let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(getpid()).tmp")
            if FileManager.default.fileExists(atPath: temporary.path) {
                try? FileManager.default.removeItem(at: temporary)
                note("\(url.lastPathComponent) can be written again")
            } else if !directoryRemoved {
                try? FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
                writesWereBlocked = true
                note("\(url.lastPathComponent) cannot be written")
            }
        case 1:
            guard !directoryRemoved else { return }
            note("THE STATE DIRECTORY IS REMOVED")
            try? FileManager.default.removeItem(at: root)
            directoryRemoved = true
            if dice.chance(0.5) {
                try? client.prepare()
                directoryMadeAnew = true
                note("and made anew by a command line")
            }
        case 2:
            // Only between steps: a process that dies does not go on with what it was doing.
            guard !directoryRemoved, !quitAsked, depth == 0 else { return }
            note("THE TOOL DIES AND STARTS AGAIN")
            // Answers that were owed die with it.
            direct.removeAll { (replies[$0.id] ?? 0) == 0 }
            posted.removeAll()
            host.doctorCompletions = []
            platform.driver = nil
            gate = TerminationGate()
            boot()
            if !restoresFailed {
                for target in [tz, xpc] where host.toolWrote[target] != nil && host.external[target] == host.toolWrote[target] {
                    broken.append("\(target.displayName), left by the run that died, is still there after the next start")
                }
            }
        case 3:
            note("a logout is announced")
            depth += 1
            service.noteLogoutAnnounced()
            depth -= 1
        default:
            break
        }
    }

    /// What can happen while a call of the service waits with the run loop running.
    func runLoopRuns(inside what: String) {
        let helper = what.hasPrefix("launchctl")
        guard depth < 6, !ended, dice.chance(helper ? helperChance : 0.7) else { return }
        note("(the run loop runs inside \(what))")
        depth += 1
        for _ in 0..<dice.int(1, 2) where !ended {
            switch dice.int(0, 9) {
            case 0, 1, 2: postAndLook()
            case 3: timePasses()
            case 4: systemAsks(logout: dice.chance(0.3))
            case 5: machine()
            // The self-check runs one step after the other: none of its own inside its own call.
            case 6: if helper { look() } else { selfCheck() }
            case 7: if helper { look() } else { filesAndDirectory() }
            case 8: look()
            default: if service.hasWaiters { service.tick() }
            }
        }
        depth -= 1
    }

    var helperChance = 0.15

    /// A broken rule without the particulars, for counting.
    static func kind(_ line: String) -> String {
        var out = line.replacingOccurrences(of: "__XPC_TZ", with: "TZ")
        for marker in [" was taken from the inbox", " (handled directly)", " was answered "] {
            if let range = out.range(of: marker) { out = "a command" + out[range.lowerBound...] }
        }
        return out
    }

    /// After every step that is over: what the tool put outside and is still there is on record.
    func checkTheJournalKnows() {
        guard !ended else { return }
        for (target, value) in host.toolWrote where host.external[target] == value {
            if service.manifest.entry(for: target) == nil {
                broken.append("\(target.displayName) holds what the tool wrote and the journal has no entry for it")
            }
        }
    }

    func step() {
        switch dice.int(0, 19) {
        case 0, 1, 2, 3: postAndLook()
        case 4, 5, 6: handleDirectly()
        case 7, 8: click()
        case 9, 10, 11: timePasses()
        case 12, 13: machine()
        case 14, 15: selfCheck()
        case 16: filesAndDirectory()
        case 17: if dice.chance(0.3) { systemAsks(logout: dice.chance(0.3)) } else { look() }
        case 18: filesAndDirectory()
        default: look()
        }
    }

    func run(steps: Int) {
        for _ in 0..<steps where !ended {
            step()
            checkTheJournalKnows()
        }
        // Whatever happened: asked to quit, the tool is gone within the time a quit waits.
        if !ended {
            note("-- the end of the story: the tool is asked to quit")
            if !directoryRemoved {
                let id = UUID().uuidString
                direct.append((id, "the last quit"))
                looksOnStack += 1
                service.handle(CLIRequest(id: id, createdAt: platform.clock, command: .quit(handover: false))) { [unowned self] _ in
                    self.replies[id, default: 0] += 1
                }
                looksOnStack -= 1
            }
            var waited = 0.0
            while !ended, waited < 45 {
                platform.advance(1)
                waited += 1
                if service.hasWaiters { service.tick() }
                if Int(waited) % 5 == 0 { service.pollInbox() }
            }
            if !ended { broken.append("asked to quit, the process has not ended after \(Int(waited)) s") }
        }
        checkAfterwards()
    }
}

final class ServiceChaosTests: XCTestCase {
    func testRandomStoriesKeepTheRulesOfQuittingJournallingAndTheLostDirectory() throws {
        try drive(seeds: 1...1200, steps: 14, helper: false)
    }

    func testLongerStories() throws {
        try drive(seeds: 10_001...10_400, steps: 40, helper: false)
    }

    // MARK: A host call that lets something else in (finding N1 of the review before the release)
    //
    // The real host used to wait for launchctl with the run loop running, so that a look at the
    // inbox or the system's question could arrive in the middle of a reconciliation. It no longer
    // does (SystemFacts.run blocks), and nothing in the service is written to survive that. What
    // is kept here is the half that holds either way: "finished" is not said before it is true.

    private func bench() throws -> (root: URL, store: Store, platform: FakePlatform, host: RSProbeHost, service: Service) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-rn1-\(UUID().uuidString)", isDirectory: true)
        let store = Store(home: root)
        try store.prepare()
        let platform = FakePlatform()
        let host = RSProbeHost()
        host.platform = platform
        host.helperRunsTheRunLoop = true
        let service = Service(store: store, platform: platform, host: host,
                              catalog: ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Europe/Berlin"]), version: "0.1.0", language: .en)
        platform.driver = service.driver
        service.start()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return (root, store, platform, host, service)
    }

    /// The system's question (Activity Monitor's Quit) arrives while a quit of the tool's own is
    /// taking the self-check's variables back. `quitFinished` is already true, so the app
    /// delegate answers "now".
    func testN1_theQuestionIsNotAnsweredNowWhileTheQuitIsStillTakingThingsBack() throws {
        let made = try bench()
        let (host, service) = (made.host, made.service)
        let tz = OwnedTarget.sessionEnv(name: "TZ")
        let xpc = OwnedTarget.sessionEnv(name: "__XPC_TZ")
        XCTAssertEqual(service.beginSessionProbe("Europe/Berlin"), .started)

        var gate = TerminationGate()
        var answer: TerminationGate.Answer?
        var leftWhenAnswered: [String] = []
        var quitAnsweredWhenAnswered = false
        var quitAnswers = 0
        host.onTerminate = { _ = gate.finished() }
        host.insideACall = { what in
            guard what == "launchctl setenv", answer == nil else { return }
            // AppDelegate.applicationShouldTerminate
            gate.beginDeciding()
            service.beginQuit(handover: false, completion: {})
            answer = gate.decide(quitFinished: service.quitFinished)
            leftWhenAnswered = [tz, xpc].filter { host.external[$0] != nil }.map(\.displayName)
            quitAnsweredWhenAnswered = quitAnswers > 0
        }
        service.handle(CLIRequest(id: UUID().uuidString, createdAt: made.platform.clock, command: .quit(handover: false))) { _ in quitAnswers += 1 }

        XCTAssertNotNil(answer, "the question was asked")
        if answer == .now {
            // "Now" ends the process on the spot.
            XCTAssertEqual(leftWhenAnswered, [], "the process ends with the self-check's variable still in the login session")
            XCTAssertTrue(quitAnsweredWhenAnswered, "and the quit command that was being carried out is never answered")
        }
    }

    private func drive(seeds: ClosedRange<UInt64>, steps: Int, helper: Bool) throws {
        var failures: [String] = []
        var caveats: [String: Int] = [:]
        var firstCaveat = ""
        var seen: [String: Int] = [:]
        var kinds: [String: Int] = [:]
        var examples: [String: String] = [:]
        for seed in seeds {
            let story = try RSStory(seed: seed)
            story.host.helperRunsTheRunLoop = helper
            story.run(steps: steps)
            if story.directoryRemoved { seen["directory removed", default: 0] += 1 }
            if story.directoryMadeAnew { seen["directory made anew", default: 0] += 1 }
            if story.quitAsked { seen["quit asked before the end", default: 0] += 1 }
            if story.answers.contains(.later) { seen["answered later", default: 0] += 1 }
            if story.asked.contains(.reply) { seen["reply given", default: 0] += 1 }
            if story.asked.contains(.terminate) { seen["asked to be ended", default: 0] += 1 }
            if story.asked.contains(.nothing) { seen["finished inside the question", default: 0] += 1 }
            if story.host.applied.contains(where: { $0.target == .sessionEnv(name: "TZ") }) { seen["session variable written", default: 0] += 1 }
            if story.story.contains(where: { $0.contains("DIES") }) { seen["tool died", default: 0] += 1 }
            if story.story.contains(where: { $0.hasPrefix("        ") }) { seen["nested three deep", default: 0] += 1 }
            for line in Set(story.broken.map(RSStory.kind)) {
                kinds[line, default: 0] += 1
                if examples[line] == nil || story.story.count < (examples[line]?.split(separator: "\n").count ?? 0) {
                    examples[line] = story.account
                }
            }
            if !story.broken.isEmpty, failures.count < 6 {
                failures.append(story.broken.joined(separator: "; ") + story.account)
            } else if !story.broken.isEmpty {
                failures.append(story.broken.joined(separator: "; ") + " (seed \(seed))")
            }
            for line in story.caveats {
                let kind = line.contains("[inside a look]") ? "taken in a look, unanswered when the process ended" : "being handled when the process ended"
                caveats[kind, default: 0] += 1
                if firstCaveat.isEmpty { firstCaveat = line + story.account }
            }
        }
        print("REVIEW-CHAOS: \(seeds.count) stories of \(steps) steps, \(failures.count) broken; caveats: \(caveats)")
        print("REVIEW-CHAOS saw: \(seen.sorted { $0.key < $1.key })")
        if !kinds.isEmpty { print("REVIEW-CHAOS broken, by kind: \(kinds.sorted { $0.value > $1.value })") }
        for (kind, example) in examples.sorted(by: { $0.key < $1.key }) { print("REVIEW-CHAOS shortest story for \"\(kind)\":\(example)\n") }
        if !firstCaveat.isEmpty { print("REVIEW-CHAOS first caveat: \(firstCaveat)") }
        XCTAssertEqual(failures.count, 0, "see the stories printed above")
    }
}
