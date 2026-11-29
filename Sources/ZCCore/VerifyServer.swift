import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The sockets under `VerifyHTTP`: two listeners on the loopback address, with ports the system
/// picks, alive for one check. What a request gets is decided by `VerifyHTTP`; this class only
/// moves bytes. Plain POSIX sockets, so that it behaves the same in the tests on Linux as in the app.
///
/// One thread waits for connections and each connection is served on a thread of its own, so a
/// client that connects and says nothing (browsers open spare connections) delays nobody else.
/// `onResult` and `log` are called on those threads.
public final class VerifyServer: @unchecked Sendable {
    /// How long a client may take to send its request.
    public var requestSeconds: Double = 10
    public static let maxConnections = 32

    private let page: Data
    private let log: (String) -> Void
    private let onResult: (Data) -> Void

    private let lock = NSLock()
    private var site: VerifySite?
    private var stopping = false
    private var resultTaken = false
    private var active = 0

    /// `onResult` gets the one result this server accepts.
    public init(page: Data, log: @escaping (String) -> Void = { _ in }, onResult: @escaping (Data) -> Void) {
        self.page = page
        self.log = log
        self.onResult = onResult
    }

    /// Binds both sockets to 127.0.0.1 and starts serving. `nil` when that is not possible, or
    /// when the server was started before.
    public func start() -> VerifySite? {
        lock.lock()
        let fresh = site == nil && !stopping
        lock.unlock()
        guard fresh, let main = VerifyServer.listener() else { return nil }
        guard let alt = VerifyServer.listener() else {
            close(main.descriptor)
            return nil
        }
        let made = VerifySite(token: VerifySite.makeToken(), frameToken: VerifySite.makeToken(),
                              mainPort: main.port, altPort: alt.port, page: page)
        lock.lock()
        site = made
        lock.unlock()
        let descriptors = [main.descriptor, alt.descriptor]
        Thread.detachNewThread { [self] in acceptLoop(descriptors, site: made) }
        return made
    }

    /// Stops accepting; the listening sockets are closed within a moment. Safe to call more than once.
    public func stop() {
        lock.lock()
        stopping = true
        lock.unlock()
    }

    private var isStopping: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopping
    }

    // MARK: Sockets

    private static func listener() -> (descriptor: Int32, port: Int)? {
        #if canImport(Glibc)
        let descriptor = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard descriptor >= 0 else { return nil }
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0                                              // the system picks one
        address.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian) // 127.0.0.1, nothing else
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, size) }
        }
        var actual = sockaddr_in()
        var length = size
        let named = withUnsafeMutablePointer(to: &actual) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        let port = Int(UInt16(bigEndian: actual.sin_port))
        guard bound == 0, named == 0, port > 0, listen(descriptor, 16) == 0 else {
            close(descriptor)
            return nil
        }
        // Never block in accept(): the loop must be able to notice that it should stop.
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        return (descriptor, port)
    }

    private func acceptLoop(_ descriptors: [Int32], site: VerifySite) {
        var waiting = descriptors.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
        while !isStopping {
            guard poll(&waiting, nfds_t(waiting.count), 200) > 0 else { continue }
            for (index, entry) in waiting.enumerated() where entry.revents & Int16(POLLIN) != 0 {
                let client = accept(entry.fd, nil, nil)
                guard client >= 0 else { continue }
                lock.lock()
                let room = active < VerifyServer.maxConnections && !stopping
                if room { active += 1 }
                lock.unlock()
                guard room else {
                    close(client)
                    continue
                }
                let role: VerifyRole = index == 0 ? .main : .alt
                Thread.detachNewThread { [self] in
                    serve(client, role: role, site: site)
                    close(client)
                    lock.lock()
                    active -= 1
                    lock.unlock()
                }
            }
        }
        for descriptor in descriptors { close(descriptor) }
    }

    private func serve(_ client: Int32, role: VerifyRole, site: VerifySite) {
        // An accepted socket may inherit the listener's non-blocking mode; this code wants timeouts instead.
        _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
        var patience = timeval(tv_sec: 1, tv_usec: 0)
        _ = setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        #if canImport(Darwin)
        // A client that has gone away must not end this process with SIGPIPE.
        var on: Int32 = 1
        _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif

        var request = Data()
        var progress = VerifyHTTP.Progress.incomplete
        var chunk = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(requestSeconds)
        while progress == .incomplete, Date() < deadline, !isStopping {
            let count = recv(client, &chunk, chunk.count, 0)
            if count > 0 {
                request.append(contentsOf: chunk[0..<count])
                progress = VerifyHTTP.progress(of: request)
            } else if count == 0 {
                break                                   // the client closed its side
            } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                break
            }
        }
        // A connection that never sent a whole request gets no answer.
        guard progress != .incomplete else { return }

        lock.lock()
        let reply = VerifyHTTP.reply(to: request, role: role, site: site, resultTaken: resultTaken)
        if reply.result != nil { resultTaken = true }
        lock.unlock()

        let sent = VerifyServer.send(reply.response, to: client, until: Date().addingTimeInterval(5))
        _ = shutdown(client, Int32(SHUT_WR))
        log("verify: \(reply.note)\(sent ? "" : " (the answer was not delivered)")")
        if let result = reply.result { onResult(result) }

        // Closing with unread input makes the system reset the connection, which can cost the
        // client the answer it was just sent. Take what is still coming, within limits.
        var drained = 0
        let patienceEnds = Date().addingTimeInterval(1)
        while drained < 256 * 1024, Date() < patienceEnds {
            let count = recv(client, &chunk, chunk.count, 0)
            guard count > 0 else { break }
            drained += count
        }
    }

    private static func send(_ data: Data, to client: Int32, until deadline: Date) -> Bool {
        #if canImport(Glibc)
        let flags = Int32(MSG_NOSIGNAL)
        #else
        let flags: Int32 = 0
        #endif
        let bytes = [UInt8](data)
        var offset = 0
        while offset < bytes.count {
            guard Date() < deadline else { return false }
            let count = bytes[offset...].withUnsafeBytes { buffer in
                #if canImport(Glibc)
                return Glibc.send(client, buffer.baseAddress, buffer.count, flags)
                #else
                return Darwin.send(client, buffer.baseAddress, buffer.count, flags)
                #endif
            }
            if count > 0 {
                offset += count
            } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                return false
            }
        }
        return true
    }
}
