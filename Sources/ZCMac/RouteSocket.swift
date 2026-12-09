import Darwin
import Foundation
import ZCCore

/// The routing-socket lookup (`RouteQuery`) carried out: a routing socket is opened, one `RTM_GET`
/// written, and its replies read until the kernel's answer to this process and this number comes,
/// for at most a second. Nothing is sent to the destination and no socket is connected to it: the
/// kernel's routing table is read, as `route -n get` reads it (docs/DESIGN.md, "Route lookups").
///
/// Blocking for up to `timeout` seconds: call it off the main thread.
public enum RouteSocket {
    /// What the kernel said: the error of the write (no route: ESRCH), or its reply; neither when
    /// the socket could not be opened or no answer came in time.
    public struct Lookup: Equatable {
        public var writeError: Int32?
        public var reply: RouteQuery.Reply?
    }

    public static func lookup(_ target: RouteQuery.Target, timeout: Double = 1) -> Lookup {
        // As the helper opens its own (SystemEvents): every routing message of the system comes to
        // this socket as well, and the kernel's answer to ours among them.
        let socketFD = socket(AF_ROUTE, SOCK_RAW, AF_UNSPEC)
        guard socketFD >= 0 else { return Lookup(writeError: nil, reply: nil) }
        defer { close(socketFD) }
        // Each read waits a fifth of a second at most; the loop below keeps to `timeout`.
        var wait = timeval(tv_sec: 0, tv_usec: 200_000)
        guard setsockopt(socketFD, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
            return Lookup(writeError: nil, reply: nil)
        }
        let sequence = Sequence.shared.next()
        let message = RouteQuery.request(for: target, sequence: sequence)
        let written = message.withUnsafeBytes { write(socketFD, $0.baseAddress, $0.count) }
        // No route: the write itself is refused (route(8) prints "not in table").
        if written < 0 { return Lookup(writeError: errno, reply: nil) }
        guard written == message.count else { return Lookup(writeError: nil, reply: nil) }
        let pid = getpid()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var buffer = [UInt8](repeating: 0, count: 2048)
        while ProcessInfo.processInfo.systemUptime < deadline {
            let count = buffer.withUnsafeMutableBytes { read(socketFD, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                break
            }
            if count == 0 { break }
            if let reply = RouteQuery.Reply(Array(buffer[0..<count])), reply.answers(sequence: sequence, pid: pid) {
                return Lookup(writeError: nil, reply: reply)
            }
        }
        return Lookup(writeError: nil, reply: nil)
    }

    /// The target of a numeric address ("1.1.1.1", "fe80::1%en0"), "default" or "default6";
    /// `nil` for anything else.
    public static func target(_ text: String) -> RouteQuery.Target? {
        RouteQuery.Target(text: text, scopeIndex: { name in
            let index = if_nametoindex(name)
            return index > 0 ? UInt32(index) : nil
        })
    }

    /// The name of the interface with this index, when there is one.
    public static func name(ofIndex index: UInt16) -> String? {
        var buffer = [CChar](repeating: 0, count: 64)
        guard if_indextoname(UInt32(index), &buffer) != nil else { return nil }
        let name = String(cString: buffer)
        return name.isEmpty ? nil : name
    }

    /// The numbers of this process's lookups: the kernel's answer carries the one it answers.
    private final class Sequence: @unchecked Sendable {
        static let shared = Sequence()
        private let lock = NSLock()
        private var last = Int32.random(in: 1...0x0FFF_FFFF)

        func next() -> Int32 {
            lock.lock()
            defer { lock.unlock() }
            last = last == Int32.max ? 1 : last + 1
            return last
        }
    }
}
