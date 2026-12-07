import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// A minimal HTTP/1.1 client for the control interfaces VPN clients offer on this Mac: a Unix
// socket (mihomo's `external-controller-unix`) or a TCP port on a loopback address. URLSession
// cannot speak over a Unix socket, and these interfaces need nothing more than one GET per
// connection: `Connection: close`, an answer framed by Content-Length, by chunks, or by the end
// of the connection, a size limit and a deadline.
//
// Nothing here ever connects anywhere but this Mac: `LocalAddress` only holds a socket path or a
// loopback address, and the secret that goes with a request must never travel further.

/// Where a control interface listens: a Unix socket, or a TCP port on a loopback address.
public enum LocalAddress: Hashable, Sendable, CustomStringConvertible {
    case unix(path: String)
    /// `host` is always a loopback address (127.0.0.0/8 or ::1).
    case tcp(host: String, port: Int)

    /// A controller address as clients write it in their settings and command lines:
    /// "127.0.0.1:9090", ":9090", "0.0.0.0:9090", "localhost:9097", "[::1]:9090", "[::]:9090",
    /// optionally after "http://". A wildcard host means "every address of this Mac", so the
    /// interface is reached on 127.0.0.1. `nil` for anything else: another machine, https, a
    /// path, credentials, a missing or out-of-range port.
    public init?(controller text: String) {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if rest.lowercased().hasPrefix("http://") { rest = String(rest.dropFirst("http://".count)) }
        if rest.hasSuffix("/") { rest = String(rest.dropLast()) }
        guard !rest.isEmpty, !rest.contains("/"), !rest.contains("@"), !rest.contains("?"), !rest.contains("#"),
              !rest.contains(where: { $0.isWhitespace }) else { return nil }
        let host: String
        let portText: Substring
        if rest.hasPrefix("[") {
            guard let close = rest.firstIndex(of: "]") else { return nil }
            host = String(rest[rest.index(after: rest.startIndex)..<close])
            let tail = rest[rest.index(after: close)...]
            guard tail.hasPrefix(":") else { return nil }
            portText = tail.dropFirst()
        } else {
            let parts = rest.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            host = String(parts[0])
            portText = parts[1]
        }
        guard let port = Int(portText), (1...65_535).contains(port), String(port) == portText else { return nil }
        let lowered = host.lowercased()
        if lowered.isEmpty || lowered == "0.0.0.0" || lowered == "::" || lowered == "*" || lowered == "localhost" {
            self = .tcp(host: "127.0.0.1", port: port)
        } else if EnvironmentParse.isLoopback(lowered) {
            self = .tcp(host: lowered, port: port)
        } else {
            return nil
        }
    }

    public var description: String {
        switch self {
        case .unix(let path): return "unix:\(path)"
        case .tcp(let host, let port): return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
        }
    }

    /// The Host header a request carries.
    var hostHeader: String {
        switch self {
        case .unix: return "localhost"
        case .tcp: return description
        }
    }
}

public enum LocalHTTP {
    public struct Response: Equatable, Sendable {
        public var status: Int
        /// Header names in lower case.
        public var headers: [String: String]
        public var body: Data

        public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
            self.status = status
            self.headers = headers
            self.body = body
        }
    }

    public enum Failure: Error, Equatable, Sendable {
        /// Nothing listens there: no such socket file, or the connection was refused.
        case nobodyListens
        /// The socket exists but this process may not use it.
        case notAllowed
        case timedOut
        /// The answer is larger than the limit.
        case tooLarge
        /// What came back is not an HTTP answer.
        case malformed
        /// Anything else the system reported, by its errno.
        case system(Int32)
    }

    /// The bytes of one GET request. Header names and values with a line break are left out:
    /// a value read from another program's file must not be able to add a header of its own.
    public static func request(path: String, host: String, headers: [String: String]) -> Data {
        var text = "GET \(path) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            let unsafe = { (s: String) in s.contains("\r") || s.contains("\n") || s.contains("\0") }
            guard !name.isEmpty, !unsafe(name), !unsafe(value) else { continue }
            text += "\(name): \(value)\r\n"
        }
        text += "\r\n"
        return Data(text.utf8)
    }

    public enum Parse: Equatable {
        case needMore
        case done(Response)
        case malformed
    }

    /// Reads an answer from the bytes received so far. `ended` is true once the other side has
    /// closed the connection: an answer without Content-Length or chunks ends there.
    public static func parse(_ bytes: [UInt8], ended: Bool) -> Parse {
        let separator: [UInt8] = [13, 10, 13, 10]
        guard let headEnd = find(separator, in: bytes, from: 0) else {
            return ended || bytes.count > 64 * 1024 ? .malformed : .needMore
        }
        let head = String(decoding: bytes[0..<headEnd], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let statusLine = lines.removeFirst()
        let statusParts = statusLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard statusParts.count >= 2, statusParts[0].hasPrefix("HTTP/1."),
              statusParts[1].count == 3, let status = Int(statusParts[1]), (100...599).contains(status) else { return .malformed }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .malformed }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return .malformed }
            headers[name] = headers[name].map { "\($0), \(value)" } ?? value
        }
        let bodyStart = headEnd + separator.count
        let body = Array(bytes[bodyStart...])

        if let encoding = headers["transfer-encoding"]?.lowercased(), encoding.contains("chunked") {
            switch dechunk(body) {
            case .complete(let data): return .done(Response(status: status, headers: headers, body: data))
            case .incomplete: return ended ? .malformed : .needMore
            case .malformed: return .malformed
            }
        }
        if let lengthText = headers["content-length"] {
            guard let length = Int(lengthText), length >= 0 else { return .malformed }
            if body.count >= length {
                return .done(Response(status: status, headers: headers, body: Data(body[0..<length])))
            }
            return ended ? .malformed : .needMore
        }
        if status == 204 || status == 304 || (100...199).contains(status) {
            return .done(Response(status: status, headers: headers, body: Data()))
        }
        return ended ? .done(Response(status: status, headers: headers, body: Data(body))) : .needMore
    }

    private enum Dechunked { case complete(Data), incomplete, malformed }

    private static func dechunk(_ bytes: [UInt8]) -> Dechunked {
        var data = Data()
        var index = 0
        let lineEnd: [UInt8] = [13, 10]
        while true {
            guard let end = find(lineEnd, in: bytes, from: index) else { return .incomplete }
            let sizeLine = String(decoding: bytes[index..<end], as: UTF8.self)
            let sizeText = sizeLine.split(separator: ";", maxSplits: 1).first.map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard !sizeText.isEmpty, sizeText.count <= 8, let size = Int(sizeText, radix: 16), size >= 0 else { return .malformed }
            index = end + 2
            if size == 0 {
                // Trailers, if any, end with an empty line. A last chunk is enough to know the
                // body is whole even if the final line break has not arrived.
                return .complete(data)
            }
            guard bytes.count >= index + size + 2 else { return .incomplete }
            data.append(contentsOf: bytes[index..<(index + size)])
            guard bytes[index + size] == 13, bytes[index + size + 1] == 10 else { return .malformed }
            index += size + 2
        }
    }

    private static func find(_ needle: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        guard needle.count > 0, bytes.count >= needle.count, start <= bytes.count - needle.count else { return nil }
        var index = start
        while index <= bytes.count - needle.count {
            if bytes[index] == needle[0] && Array(bytes[index..<(index + needle.count)]) == needle { return index }
            index += 1
        }
        return nil
    }

    // MARK: Transport

    /// One GET over a fresh connection. Blocks for at most `timeout` seconds; never call it on
    /// the main thread.
    public static func get(_ address: LocalAddress, path: String, headers: [String: String] = [:],
                           timeout: Double = 2, limit: Int = 8 * 1024 * 1024) -> Result<Response, Failure> {
        let deadline = Date().addingTimeInterval(timeout)
        let connected = connect(address, until: deadline)
        guard case .success(let descriptor) = connected else {
            if case .failure(let failure) = connected { return .failure(failure) }
            return .failure(.malformed)
        }
        defer { close(descriptor) }

        let request = [UInt8](request(path: path, host: address.hostHeader, headers: headers))
        guard send(request, to: descriptor, until: deadline) else {
            return .failure(Date() >= deadline ? .timedOut : .system(errno))
        }

        var received: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            switch parse(received, ended: false) {
            case .done(let response): return .success(response)
            case .malformed: return .failure(.malformed)
            case .needMore: break
            }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return .failure(.timedOut) }
            var waiting = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&waiting, 1, Int32(max(1, min(remaining * 1000, 60_000))))
            if ready < 0 {
                if errno == EINTR { continue }
                return .failure(.system(errno))
            }
            if ready == 0 { continue }
            let count = recv(descriptor, &chunk, chunk.count, 0)
            if count > 0 {
                received.append(contentsOf: chunk[0..<count])
                if received.count > limit { return .failure(.tooLarge) }
            } else if count == 0 {
                switch parse(received, ended: true) {
                case .done(let response): return .success(response)
                default: return .failure(.malformed)
                }
            } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                return .failure(.system(errno))
            }
        }
    }

    private static func connect(_ address: LocalAddress, until deadline: Date) -> Result<Int32, Failure> {
        #if canImport(Glibc)
        let stream = Int32(SOCK_STREAM.rawValue)
        #else
        let stream = SOCK_STREAM
        #endif
        let descriptor: Int32
        let result: Int32
        switch address {
        case .unix(let path):
            var socketAddress = sockaddr_un()
            let capacity = MemoryLayout.size(ofValue: socketAddress.sun_path)
            let bytes = Array(path.utf8)
            guard !bytes.isEmpty, bytes.count < capacity, !bytes.contains(0) else { return .failure(.nobodyListens) }
            descriptor = socket(AF_UNIX, stream, 0)
            guard descriptor >= 0 else { return .failure(.system(errno)) }
            socketAddress.sun_family = sa_family_t(AF_UNIX)
            #if canImport(Darwin)
            socketAddress.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            #endif
            withUnsafeMutableBytes(of: &socketAddress.sun_path) { raw in
                for (offset, byte) in bytes.enumerated() { raw[offset] = byte }
                raw[bytes.count] = 0
            }
            prepare(descriptor)
            result = withUnsafePointer(to: &socketAddress) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Glue.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
        case .tcp(let host, let port):
            guard let parsed = IPAddress(host), EnvironmentParse.isLoopback(host) else { return .failure(.nobodyListens) }
            switch parsed.family {
            case .ipv4:
                descriptor = socket(AF_INET, stream, 0)
                guard descriptor >= 0 else { return .failure(.system(errno)) }
                var socketAddress = sockaddr_in()
                #if canImport(Darwin)
                socketAddress.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                #endif
                socketAddress.sin_family = sa_family_t(AF_INET)
                socketAddress.sin_port = in_port_t(UInt16(port)).bigEndian
                let b = parsed.bytes
                let value = UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
                socketAddress.sin_addr = in_addr(s_addr: value.bigEndian)
                prepare(descriptor)
                result = withUnsafePointer(to: &socketAddress) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Glue.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            case .ipv6:
                descriptor = socket(AF_INET6, stream, 0)
                guard descriptor >= 0 else { return .failure(.system(errno)) }
                var socketAddress = sockaddr_in6()
                #if canImport(Darwin)
                socketAddress.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
                #endif
                socketAddress.sin6_family = sa_family_t(AF_INET6)
                socketAddress.sin6_port = in_port_t(UInt16(port)).bigEndian
                withUnsafeMutableBytes(of: &socketAddress.sin6_addr) { raw in
                    for (offset, byte) in parsed.bytes.enumerated() where offset < raw.count { raw[offset] = byte }
                }
                prepare(descriptor)
                result = withUnsafePointer(to: &socketAddress) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Glue.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                    }
                }
            }
        }
        if result == 0 { return accepted(descriptor, address) }
        let failure = errno
        if failure == EINPROGRESS || failure == EAGAIN || failure == EINTR {
            // Wait for the connection to finish, then ask how it went.
            while true {
                let remaining = deadline.timeIntervalSinceNow
                guard remaining > 0 else {
                    close(descriptor)
                    return .failure(.timedOut)
                }
                var waiting = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                let ready = poll(&waiting, 1, Int32(max(1, min(remaining * 1000, 60_000))))
                if ready < 0 && errno == EINTR { continue }
                guard ready > 0 else {
                    close(descriptor)
                    return .failure(ready == 0 ? .timedOut : .system(errno))
                }
                var problem: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &problem, &length) == 0 else {
                    let error = errno
                    close(descriptor)
                    return .failure(.system(error))
                }
                if problem == 0 { return accepted(descriptor, address) }
                close(descriptor)
                return .failure(classify(problem))
            }
        }
        close(descriptor)
        return .failure(classify(failure))
    }

    /// A connection that stands. Over a socket file one more thing is asked: who is at the other
    /// end. Whoever may create a file where a client's socket is expected could otherwise answer
    /// in the client's place (the file's owner is looked at when the socket is found, but that
    /// was then, and a path can name another file by now). The kernel says which user the
    /// listening process runs as, and only this user's own processes and root's are heard.
    private static func accepted(_ descriptor: Int32, _ address: LocalAddress) -> Result<Int32, Failure> {
        guard case .unix = address else { return .success(descriptor) }
        guard peerIsTrusted(owner: peerOwner(descriptor), user: UInt32(geteuid())) else {
            close(descriptor)
            return .failure(.notAllowed)
        }
        return .success(descriptor)
    }

    /// Whether the process at the other end of a socket file may be heard: this user's own, or
    /// root's. Not known is not trusted.
    static func peerIsTrusted(owner: UInt32?, user: UInt32) -> Bool {
        guard let owner = owner else { return false }
        return owner == user || owner == 0
    }

    /// The user the process at the other end of a connected socket file runs as, from the kernel.
    static func peerOwner(_ descriptor: Int32) -> UInt32? {
        #if canImport(Darwin)
        var user: uid_t = 0
        var group: gid_t = 0
        return getpeereid(descriptor, &user, &group) == 0 ? UInt32(user) : nil
        #else
        // Linux (where only the tests run): the kernel fills in pid, uid, gid, 32 bits each.
        var credentials = [UInt32](repeating: 0, count: 3)
        var length = socklen_t(MemoryLayout<UInt32>.size * credentials.count)
        guard getsockopt(descriptor, SOL_SOCKET, SO_PEERCRED, &credentials, &length) == 0,
              Int(length) == MemoryLayout<UInt32>.size * credentials.count else { return nil }
        return credentials[1]
        #endif
    }

    private static func classify(_ error: Int32) -> Failure {
        switch error {
        case ECONNREFUSED, ENOENT, ENOTSOCK, ECONNRESET: return .nobodyListens
        case EACCES, EPERM: return .notAllowed
        case ETIMEDOUT: return .timedOut
        default: return .system(error)
        }
    }

    /// Non-blocking, so that every wait has a deadline; and a peer that goes away must not end
    /// this process with SIGPIPE.
    private static func prepare(_ descriptor: Int32) {
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        #if canImport(Darwin)
        var on: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    private static func send(_ bytes: [UInt8], to descriptor: Int32, until deadline: Date) -> Bool {
        #if canImport(Glibc)
        let flags = Int32(MSG_NOSIGNAL)
        #else
        let flags: Int32 = 0
        #endif
        var offset = 0
        while offset < bytes.count {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return false }
            let count = bytes[offset...].withUnsafeBytes { buffer in
                Glue.send(descriptor, buffer.baseAddress, buffer.count, flags)
            }
            if count > 0 {
                offset += count
            } else if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                var waiting = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                _ = poll(&waiting, 1, Int32(max(1, min(remaining * 1000, 60_000))))
            } else {
                return false
            }
        }
        return true
    }
}

/// The C functions whose names this file shadows with its own.
private enum Glue {
    static func connect(_ descriptor: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 {
        #if canImport(Glibc)
        return Glibc.connect(descriptor, address, length)
        #else
        return Darwin.connect(descriptor, address, length)
        #endif
    }

    static func send(_ descriptor: Int32, _ buffer: UnsafeRawPointer?, _ count: Int, _ flags: Int32) -> Int {
        #if canImport(Glibc)
        return Glibc.send(descriptor, buffer, count, flags)
        #else
        return Darwin.send(descriptor, buffer, count, flags)
        #endif
    }
}
