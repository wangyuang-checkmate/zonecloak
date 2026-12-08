import AppKit
import CoreGraphics
import Darwin
import ZCCore
import ZCMac

/// What only macOS can do for the updater (`UpdateHost`, 0.4.0). Every decision is
/// `UpdateCoordinator`'s; this gathers its facts, hands its request to the helper, reads the
/// helper's result file, keeps its file and its timer. Called on the main thread, as the
/// coordinator is.
final class AgentUpdateHost: UpdateHost {
    private let store: Store
    private let userHome: String
    private let send: (HelperRequest, @escaping (HelperReply?) -> Void) -> Void
    private let log: (String) -> Void
    private var timer: Timer?

    /// The protected apps as the helper last listed them.
    var protectedApps: () -> [ProtectedApp] = { [] }
    /// The session is ending (a logout or shut down was announced).
    var sessionEnding: () -> Bool = { false }
    /// What the window shows has changed.
    var onChange: (() -> Void)?
    /// A notice to tell the user.
    var onNotice: ((UpdateNotice) -> Void)?
    /// The time the coordinator named has come: call its `wake()`.
    var onWake: (() -> Void)?

    init(store: Store, userHome: String, send: @escaping (HelperRequest, @escaping (HelperReply?) -> Void) -> Void,
         log: @escaping (String) -> Void) {
        self.store = store
        self.userHome = userHome
        self.send = send
        self.log = log
    }

    // MARK: Facts

    func updateFacts() -> UpdateSystemFacts {
        let protected = protectedApps()
        let running = protected.contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty }
        return UpdateSystemFacts(now: Date().timeIntervalSince1970, installedVersion: CommandLineTool.version,
                                 systemVersion: SystemFacts.osVersionText(), tunnelIsDefaultRoute: AgentUpdateHost.tunnelIsDefaultRoute(),
                                 secondsSinceInput: AgentUpdateHost.secondsSinceInput(), protectedAppRunning: running,
                                 sessionEnding: sessionEnding())
    }

    /// Every route to the internet, IPv4 and IPv6 alike, leaves by a tunnel: the routing table of
    /// this Mac alone (connected UDP sockets that send nothing). A VPN that carries IPv4 only while
    /// the Mac has its own IPv6 route does not count: the update hosts answer over IPv6 too.
    static func tunnelIsDefaultRoute() -> Bool {
        EnvironmentProbe.internetGoesOnlyThroughTunnel()
    }

    /// Seconds since the last keyboard, pointer or scroll input in this session: the shortest of
    /// what the session's event state says for each kind.
    static func secondsSinceInput() -> Double? {
        let kinds: [CGEventType] = [.keyDown, .flagsChanged, .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        let seconds = kinds.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.filter { $0.isFinite && $0 >= 0 }
        return seconds.min()
    }

    // MARK: The helper

    func submitUpdate(_ submission: UpdateSubmission, completion: @escaping (UpdateReply?) -> Void) {
        log("handing an update to the system helper")
        send(.installUpdate(submission)) { reply in
            if case .update(let answer)? = reply { return completion(answer) }
            completion(nil)
        }
    }

    /// The helper's result file: opened without following a link, believed only as root's own
    /// (`UpdateResult.fileIsTrusted`), read up to its limit, parsed by the portable side.
    func readUpdateResult() -> UpdateResult? {
        let descriptor = open(HelperUpdate.resultFile, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = Darwin.stat()
        guard fstat(descriptor, &info) == 0, info.st_size >= 0,
              UpdateResult.fileIsTrusted(ownerUID: info.st_uid, mode: UInt32(info.st_mode), isRegularFile: (info.st_mode & S_IFMT) == S_IFREG,
                                         bytes: Int(info.st_size)) else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count <= UpdateLimits.resultBytes {
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                data.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                return UpdateResult.parse(data)
            } else if errno != EINTR {
                return nil
            }
        }
        return nil
    }

    // MARK: Files, notices, the window, the timer

    func clearUpdateDownloads() {
        UpdateDownloads.clear(userHome: userHome)
    }

    func post(_ notice: UpdateNotice) {
        onNotice?(notice)
    }

    func saveUpdate(_ kept: UpdatePersisted) {
        do {
            try store.saveUpdate(kept)
        } catch {
            log("update.json could not be written")
        }
    }

    func updateChanged() {
        onChange?()
    }

    func scheduleUpdateWake(at: Timestamp) {
        timer?.invalidate()
        // A timer does not count the time the Mac sleeps: the agent also wakes the coordinator at
        // a wake from sleep and every few minutes (`AppDelegate`).
        let timer = Timer(timeInterval: min(max(1, at - Date().timeIntervalSince1970), 86_400), repeats: false) { [weak self] _ in
            self?.onWake?()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}
