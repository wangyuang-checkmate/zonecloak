import XCTest
@testable import ZCCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The small HTTP client for control interfaces on this Mac: framing, limits, deadlines, and a
/// real Unix socket and TCP port served by the test itself.
final class LocalHTTPTests: XCTestCase {
    private func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

    func testAnswersFramedEveryWayAreRead() {
        let length = LocalHTTP.parse(bytes("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}"), ended: false)
        XCTAssertEqual(length, .done(LocalHTTP.Response(status: 200, headers: ["content-type": "application/json", "content-length": "2"],
                                                        body: Data("{}".utf8))))
        let chunked = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\n{\"a\"\r\nA;ext=1\r\n:12345678}\r\n0\r\n\r\n"
        guard case .done(let response) = LocalHTTP.parse(bytes(chunked), ended: false) else { return XCTFail("chunks") }
        XCTAssertEqual(String(decoding: response.body, as: UTF8.self), #"{"a":12345678}"#)
        // No length and no chunks: the answer ends with the connection.
        XCTAssertEqual(LocalHTTP.parse(bytes("HTTP/1.0 200 OK\r\n\r\nabc"), ended: false), .needMore)
        XCTAssertEqual(LocalHTTP.parse(bytes("HTTP/1.0 200 OK\r\n\r\nabc"), ended: true),
                       .done(LocalHTTP.Response(status: 200, body: Data("abc".utf8))))
        XCTAssertEqual(LocalHTTP.parse(bytes("HTTP/1.1 204 No Content\r\n\r\n"), ended: false), .done(LocalHTTP.Response(status: 204)))
        XCTAssertEqual(LocalHTTP.parse(bytes("HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\n\r\n"), ended: false),
                       .done(LocalHTTP.Response(status: 401, headers: ["content-length": "0"])))
    }

    func testPartAnswersWaitAndBrokenOnesAreRefused() {
        XCTAssertEqual(LocalHTTP.parse(bytes("HTTP/1.1 200 OK\r\nContent-Le"), ended: false), .needMore)
        XCTAssertEqual(LocalHTTP.parse(bytes("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nab"), ended: false), .needMore)
        XCTAssertEqual(LocalHTTP.parse(bytes("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nab"), ended: true), .malformed)
        XCTAssertEqual(LocalHTTP.parse(bytes("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nab"), ended: false), .needMore)
        XCTAssertEqual(LocalHTTP.parse(bytes("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nab"), ended: true), .malformed)
        XCTAssertEqual(LocalHTTP.parse(bytes("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n"), ended: false), .malformed)
        XCTAssertEqual(LocalHTTP.parse(bytes("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nabcd\r\n"), ended: false), .malformed)
        XCTAssertEqual(LocalHTTP.parse(bytes("SSH-2.0-OpenSSH\r\n\r\n"), ended: false), .malformed)
        XCTAssertEqual(LocalHTTP.parse(bytes("HTTP/1.1 2000 OK\r\n\r\n"), ended: false), .malformed)
        XCTAssertEqual(LocalHTTP.parse(bytes("HTTP/1.1 200 OK\r\nno colon here\r\n\r\n"), ended: false), .malformed)
        XCTAssertEqual(LocalHTTP.parse(bytes("HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\n"), ended: false), .malformed)
        XCTAssertEqual(LocalHTTP.parse([], ended: true), .malformed)
        XCTAssertEqual(LocalHTTP.parse([UInt8](repeating: 65, count: 70_000), ended: false), .malformed, "no head after 64 KB")
    }

    func testARequestCannotBeGivenExtraHeadersThroughAValue() {
        let text = String(decoding: LocalHTTP.request(path: "/configs", host: "localhost",
                                                      headers: ["Authorization": "Bearer a\r\nX-Evil: 1", "Accept": "application/json"]),
                          as: UTF8.self)
        XCTAssertEqual(text, "GET /configs HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nAccept: application/json\r\n\r\n")
    }

    // MARK: Over real sockets

    func testAUnixSocketIsAskedAndAnswered() throws {
        let directory = try temporaryDirectory()
        let path = directory + "/c.sock"
        let server = try XCTUnwrap(TestController(unixPath: path) { request in
            XCTAssertTrue(request.hasPrefix("GET /version HTTP/1.1\r\nHost: localhost\r\n"), request)
            // Go's server switches to chunks for bodies it cannot size in advance.
            return "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n10\r\n{\"meta\":true,\"ve\r\n10\r\nrsion\":\"v1.19.34\r\n2\r\n\"}\r\n0\r\n\r\n"
        })
        defer { server.stop() }
        let result = LocalHTTP.get(.unix(path: path), path: "/version", timeout: 5)
        guard case .success(let response) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(ClientAPI.decodeVersion(response.body), .mihomo)
    }

    func testALoopbackPortIsAskedWithItsSecret() throws {
        var seen = ""
        let server = try XCTUnwrap(TestController(unixPath: nil) { request in
            seen = request
            return "HTTP/1.1 200 OK\r\nContent-Length: 15\r\n\r\n{\"mode\":\"rule\"}"
        })
        defer { server.stop() }
        let endpoint = ClientEndpoint(address: .tcp(host: "127.0.0.1", port: server.port), dialect: .clash, secret: "s3")
        let result = LocalHTTP.get(endpoint.address, path: "/configs", headers: endpoint.headers, timeout: 5)
        guard case .success(let response) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(ClientAPI.decodeConfigs(response.body)?.mode, .rule)
        XCTAssertTrue(seen.contains("\r\nAuthorization: Bearer s3\r\n"), seen)
        XCTAssertTrue(seen.contains("\r\nHost: 127.0.0.1:\(server.port)\r\n"), seen)
    }

    func testNobodyListeningTooSlowAndTooLargeAreToldApart() throws {
        let directory = try temporaryDirectory()
        XCTAssertEqual(failure(LocalHTTP.get(.unix(path: directory + "/missing.sock"), path: "/version", timeout: 2)), .nobodyListens)
        XCTAssertEqual(failure(LocalHTTP.get(.unix(path: "/" + String(repeating: "x", count: 200)), path: "/version")), .nobodyListens,
                       "a path too long for a socket address")
        let closed = try XCTUnwrap(TestController(unixPath: nil) { _ in nil })
        let port = closed.port
        closed.stop()
        XCTAssertEqual(failure(LocalHTTP.get(.tcp(host: "127.0.0.1", port: port), path: "/version", timeout: 2)), .nobodyListens)

        let silent = try XCTUnwrap(TestController(unixPath: directory + "/slow.sock", answerDelay: 3) { _ in "HTTP/1.1 200 OK\r\n\r\n" })
        defer { silent.stop() }
        let started = Date()
        XCTAssertEqual(failure(LocalHTTP.get(.unix(path: directory + "/slow.sock"), path: "/version", timeout: 0.5)), .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.5, "the deadline holds")

        let big = String(repeating: "a", count: 300_000)
        let large = try XCTUnwrap(TestController(unixPath: directory + "/big.sock") { _ in "HTTP/1.1 200 OK\r\nContent-Length: \(big.count)\r\n\r\n\(big)" })
        defer { large.stop() }
        XCTAssertEqual(failure(LocalHTTP.get(.unix(path: directory + "/big.sock"), path: "/proxies", timeout: 5, limit: 100_000)), .tooLarge)

        let garbage = try XCTUnwrap(TestController(unixPath: directory + "/ssh.sock") { _ in "SSH-2.0-OpenSSH_9.9\r\n\r\n" })
        defer { garbage.stop() }
        XCTAssertEqual(failure(LocalHTTP.get(.unix(path: directory + "/ssh.sock"), path: "/version", timeout: 5)), .malformed)
    }

    func testOnlyLoopbackAddressesAreEverDialled() {
        XCTAssertEqual(failure(LocalHTTP.get(.tcp(host: "192.0.2.1", port: 80), path: "/version", timeout: 1)), .nobodyListens)
        XCTAssertEqual(failure(LocalHTTP.get(.tcp(host: "example.com", port: 80), path: "/version", timeout: 1)), .nobodyListens)
    }

    private func failure(_ result: Result<LocalHTTP.Response, LocalHTTP.Failure>) -> LocalHTTP.Failure? {
        if case .failure(let failure) = result { return failure }
        return nil
    }

    // MARK: who is at the other end of a socket file

    func testOnlyThisUsersAndRootsProcessesAreHeardOverASocketFile() {
        XCTAssertTrue(LocalHTTP.peerIsTrusted(owner: 501, user: 501))
        XCTAssertTrue(LocalHTTP.peerIsTrusted(owner: 0, user: 501))
        XCTAssertFalse(LocalHTTP.peerIsTrusted(owner: 502, user: 501), "another user's process")
        XCTAssertFalse(LocalHTTP.peerIsTrusted(owner: nil, user: 501), "not known is not trusted")
        XCTAssertTrue(LocalHTTP.peerIsTrusted(owner: 0, user: 0))
    }

    func testTheKernelNamesTheUserAtTheOtherEndOfASocketFile() throws {
        // The listener is this test's own process: the answer is this user.
        let directory = try temporaryDirectory()
        let path = directory + "/c.sock"
        let server = try XCTUnwrap(TestController(unixPath: path) { _ in "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok" })
        defer { server.stop() }
        // Heard, because the peer is this user's: a refusal here would be `.notAllowed`.
        guard case .success = LocalHTTP.get(.unix(path: path), path: "/version", timeout: 5) else {
            return XCTFail("this user's own listener was not heard")
        }
        // A descriptor that is no connected socket has no peer to name.
        XCTAssertNil(LocalHTTP.peerOwner(-1))
    }

    private func temporaryDirectory() throws -> String {
        // Socket paths are limited to about 100 bytes: keep the directory short.
        let path = "/tmp/zc-http-\(UInt32.random(in: 0...UInt32.max))"
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        return path
    }
}

/// A one-request-per-connection server on a Unix socket or on 127.0.0.1, answering with what
/// `answer` returns (nothing: close without answering).
final class TestController {
    let port: Int
    private let descriptor: Int32
    private let unixPath: String?
    private let lock = NSLock()
    private var stopped = false

    init?(unixPath: String?, answerDelay: Double = 0, answer: @escaping (String) -> String?) {
        #if canImport(Glibc)
        let stream = Int32(SOCK_STREAM.rawValue)
        #else
        let stream = SOCK_STREAM
        #endif
        self.unixPath = unixPath
        let fd: Int32
        var boundPort = 0
        if let unixPath = unixPath {
            unlink(unixPath)
            fd = socket(AF_UNIX, stream, 0)
            guard fd >= 0 else { return nil }
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(unixPath.utf8)
            withUnsafeMutableBytes(of: &address.sun_path) { raw in
                for (offset, byte) in bytes.enumerated() { raw[offset] = byte }
                raw[bytes.count] = 0
            }
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard bound == 0, listen(fd, 8) == 0 else { close(fd); return nil }
        } else {
            fd = socket(AF_INET, stream, 0)
            guard fd >= 0 else { return nil }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)
            let size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
            }
            var actual = sockaddr_in()
            var length = size
            _ = withUnsafeMutablePointer(to: &actual) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
            }
            guard bound == 0, listen(fd, 8) == 0 else { close(fd); return nil }
            boundPort = Int(UInt16(bigEndian: actual.sin_port))
        }
        descriptor = fd
        port = boundPort
        let listener = descriptor
        Thread.detachNewThread { [self] in
            while !isStopped {
                var waiting = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                guard poll(&waiting, 1, 100) > 0 else { continue }
                let client = accept(listener, nil, nil)
                guard client >= 0 else { continue }
                var request = [UInt8]()
                var chunk = [UInt8](repeating: 0, count: 4096)
                while !String(decoding: request, as: UTF8.self).contains("\r\n\r\n") {
                    let count = recv(client, &chunk, chunk.count, 0)
                    guard count > 0 else { break }
                    request.append(contentsOf: chunk[0..<count])
                }
                if answerDelay > 0 { Thread.sleep(forTimeInterval: answerDelay) }
                if let reply = answer(String(decoding: request, as: UTF8.self)) {
                    let out = Array(reply.utf8)
                    var offset = 0
                    while offset < out.count {
                        #if canImport(Glibc)
                        let sent = out[offset...].withUnsafeBytes { Glibc.send(client, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL)) }
                        #else
                        let sent = out[offset...].withUnsafeBytes { Darwin.send(client, $0.baseAddress, $0.count, 0) }
                        #endif
                        guard sent > 0 else { break }
                        offset += sent
                    }
                }
                close(client)
            }
            close(listener)
            if let unixPath = unixPath { unlink(unixPath) }
        }
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
        // Give the loop a moment to notice and release the address.
        Thread.sleep(forTimeInterval: 0.25)
    }
}
