import Darwin
import Foundation
import Security
import ZCCore

/// The one-method protocol of the helper (WP2's `HelperXPCProtocol`), under the same Objective-C
/// name: JSON in, JSON out (`HelperRequest` / `HelperReply`, checked in ZCCore on both sides).
@objc(DevLumenHelperProtocol)
protocol AgentHelperXPC {
    func send(_ request: Data, withReply reply: @escaping (Data) -> Void)
}

/// The agent's connection to the root helper (spec v2 §4; H1):
/// - `NSXPCConnection(machServiceName: "dev.lumen.helper", options: .privileged)`: looked up in
///   the system domain only;
/// - `setCodeSigningRequirement("cdhash H\"<pin>\"")` with the helper's own cdhash from the public
///   pin file, which only root can write: a message from any other code is refused by the system;
/// - a connection that is invalidated or interrupted is dropped and made again at the next request;
/// - every request has a time limit (`AgentHelperLink.timeout`) and is answered exactly once, on
///   the main queue: the helper's reply, or `nil` when none came;
/// - an administrator's request carries the external form of an empty authorisation (no rights, no
///   dialog here: the helper asks authd, which shows its dialog in this session), and the reference
///   is kept until the answer, then freed (review: authz-timeout0-cannot-preauthorize).
public final class HelperClient {
    private let queue = DispatchQueue(label: "dev.lumen.agent.helper-link")
    private var connection: NSXPCConnection?

    public init() {}

    /// Sends a request. `completion` runs once, on the main queue.
    public func send(_ request: HelperRequest, completion: @escaping (HelperReply?) -> Void) {
        let once = Once(completion)
        guard let data = try? HelperChannel.encode(request) else { return once.call(nil) }
        let limit = AgentHelperLink.timeout(for: request)
        queue.async { [self] in
            guard let connection = connect() else { return once.call(nil) }
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in once.call(nil) } as? AgentHelperXPC
            guard let helper = proxy else { return once.call(nil) }
            helper.send(data) { answer in once.call(try? HelperChannel.decodeReply(answer)) }
            queue.asyncAfter(deadline: .now() + limit) { once.call(nil) }
        }
    }

    /// Sends a request and waits for its answer on the calling thread, at most `limit` seconds;
    /// `true` when the helper answered. For the moment before the process ends (the session is
    /// ending): a request `send` left on a queue of this process may never leave it then, and an
    /// answer `send` hands to the main queue would never be heard. Nothing here waits for the main
    /// queue, so the main thread may call it.
    public func sendBeforeExit(_ request: HelperRequest, limit: Double) -> Bool {
        guard let data = try? HelperChannel.encode(request) else { return false }
        let answered = Flag()
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in
            guard let connection = connect(),
                  let helper = connection.remoteObjectProxyWithErrorHandler({ _ in _ = done.signal() }) as? AgentHelperXPC else {
                _ = done.signal()
                return
            }
            helper.send(data) { _ in
                answered.raise()
                _ = done.signal()
            }
        }
        _ = done.wait(timeout: .now() + limit)
        return answered.isRaised
    }

    /// An administrator's request, as `AdminSend` says (0.4.0): without an authorisation first
    /// where the request may go free (an app added, protection switched on, the chosen fixes
    /// again); only when the helper answers that it needs an administrator, once more with an
    /// empty authorisation, which the helper has authd check (its dialog). Any other request goes
    /// with the authorisation at once. `completion` runs once, on the main queue.
    public func sendAdmin(_ request: AdminRequest, completion: @escaping (HelperReply?) -> Void) {
        let first = AdminSend.first(for: request)
        guard first == .bare else { return sendAuthorized(request, completion: completion) }
        send(.admin(request, authorization: .absent)) { [weak self] reply in
            guard let self = self, AdminSend.next(after: reply, to: .bare) == .authorized else { return completion(reply) }
            self.sendAuthorized(request, completion: completion)
        }
    }

    /// An administrator's request with an empty authorisation, kept until the answer.
    private func sendAuthorized(_ request: AdminRequest, completion: @escaping (HelperReply?) -> Void) {
        var reference: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &reference) == errAuthorizationSuccess, let authorization = reference else {
            return DispatchQueue.main.async { completion(nil) }
        }
        var external = AuthorizationExternalForm()
        guard MemoryLayout<AuthorizationExternalForm>.size == AdminAuthorization.externalFormLength,
              AuthorizationMakeExternalForm(authorization, &external) == errAuthorizationSuccess else {
            AuthorizationFree(authorization, [.destroyRights])
            return DispatchQueue.main.async { completion(nil) }
        }
        let form = withUnsafeBytes(of: &external) { Data($0) }
        let held = Held(authorization)
        send(.admin(request, authorization: AdminAuthorization(externalForm: form))) { reply in
            held.free()
            completion(reply)
        }
    }

    /// The connection, made when there is none. `nil` without a pin to require: no helper is
    /// installed (or the file is not root's), and nothing would be answered.
    private func connect() -> NSXPCConnection? {
        if let made = connection { return made }
        guard let requirement = HelperClient.requirement() else { return nil }
        let made = NSXPCConnection(machServiceName: AgentHelperLink.machService, options: .privileged)
        made.setCodeSigningRequirement(requirement)
        made.remoteObjectInterface = NSXPCInterface(with: AgentHelperXPC.self)
        // Weakly: the connection holds its handlers.
        made.invalidationHandler = { [weak self, weak made] in
            guard let made = made else { return }
            self?.queue.async { self?.drop(made) }
        }
        made.interruptionHandler = { [weak self, weak made] in
            guard let made = made else { return }
            self?.queue.async { self?.drop(made) }
        }
        made.resume()
        connection = made
        return made
    }

    private func drop(_ old: NSXPCConnection) {
        guard connection === old else { return }
        connection = nil
        old.invalidate()
    }

    /// Whether the system helper is installed, by the one read the connection itself makes
    /// (`pin`): there is a pin to require. What counts as installed for the agent (it moves 0.2's
    /// files and makes its fixes only then) and what the connection accepts cannot drift apart
    /// (review INSTALL-3): both are read off the same `HelperPinRead`. A read that failed for
    /// another reason than a missing or untrusted file says `unknown`, not "not installed": told
    /// "not installed", the agent lets its own freeze go (second review round).
    public static var installation: HelperInstallation { pin().installation }

    /// The requirement from the public pin file; `nil` whenever the read gave no pin.
    static func requirement() -> String? { pin().requirement }

    /// One read of the public pin file, without following a link, believed only when the file is
    /// root's and nobody else can write it. Only the installer makes that file. Where the read
    /// stopped is reported as it is; what that means is `HelperPinRead`'s to say.
    static func pin() -> HelperPinRead {
        let descriptor = open(AgentHelperLink.pinFile, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return .openFailed(errno: errno) }
        defer { close(descriptor) }
        var info = Darwin.stat()
        guard fstat(descriptor, &info) == 0 else { return .unreadable }
        guard AgentHelperLink.pinFileIsTrusted(ownerUID: info.st_uid, mode: UInt32(info.st_mode),
                                               isRegularFile: (info.st_mode & S_IFMT) == S_IFREG),
              info.st_size > 0, info.st_size <= 256 else { return .untrusted }
        var buffer = [UInt8](repeating: 0, count: 256)
        let count = read(descriptor, &buffer, buffer.count)
        guard count > 0 else { return .unreadable }
        return .text(String(decoding: buffer[0..<count], as: UTF8.self))
    }
}

/// A completion that runs once, on the main queue, whoever calls it first.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var completion: ((HelperReply?) -> Void)?

    init(_ completion: @escaping (HelperReply?) -> Void) {
        self.completion = completion
    }

    func call(_ reply: HelperReply?) {
        lock.lock()
        let run = completion
        completion = nil
        lock.unlock()
        guard let run = run else { return }
        DispatchQueue.main.async { run(reply) }
    }
}

/// A mark raised on one thread and read on another.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    func raise() {
        lock.lock()
        raised = true
        lock.unlock()
    }

    var isRaised: Bool {
        lock.lock()
        defer { lock.unlock() }
        return raised
    }
}

/// An authorisation kept until the helper answered, then freed once.
private final class Held: @unchecked Sendable {
    private let lock = NSLock()
    private var reference: AuthorizationRef?

    init(_ reference: AuthorizationRef) {
        self.reference = reference
    }

    func free() {
        lock.lock()
        let held = reference
        reference = nil
        lock.unlock()
        if let held = held { AuthorizationFree(held, [.destroyRights]) }
    }
}
