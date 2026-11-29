import XCTest
@testable import ZCCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The verify server over real sockets on the loopback address.
final class VerifyServerTests: XCTestCase {
    private let page = Data("<!doctype html><title>verify</title><p>page</p>".utf8)
    private var servers: [VerifyServer] = []

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers = []
    }

    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Data] = []
        func add(_ data: Data) { lock.lock(); stored.append(data); lock.unlock() }
        var all: [Data] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    private func start(_ results: Results = Results(), requestSeconds: Double = 10) throws -> (VerifyServer, VerifySite) {
        let server = VerifyServer(page: page, onResult: { results.add($0) })
        server.requestSeconds = requestSeconds
        servers.append(server)
        return (server, try XCTUnwrap(server.start()))
    }

    // MARK: A minimal client

    private func connect(_ port: Int) -> Int32? {
        #if canImport(Glibc)
        let descriptor = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard descriptor >= 0 else { return nil }
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        var on: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Foundation.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            close(descriptor)
            return nil
        }
        var patience = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        return descriptor
    }

    private func write(_ text: String, to descriptor: Int32) {
        let bytes = [UInt8](text.utf8)
        #if canImport(Glibc)
        _ = send(descriptor, bytes, bytes.count, Int32(MSG_NOSIGNAL))
        #else
        _ = send(descriptor, bytes, bytes.count, 0)
        #endif
    }

    /// Everything the server sends until it closes the connection.
    private func readAll(_ descriptor: Int32) -> String {
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = recv(descriptor, &chunk, chunk.count, 0)
            guard count > 0 else { break }
            data.append(contentsOf: chunk[0..<count])
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func exchange(_ port: Int, _ request: String) -> String {
        guard let descriptor = connect(port) else { return "no connection" }
        defer { close(descriptor) }
        write(request, to: descriptor)
        return readAll(descriptor)
    }

    private func get(_ site: VerifySite, _ rest: String) -> String {
        exchange(site.mainPort, "GET /\(site.token)/\(rest) HTTP/1.1\r\nHost: 127.0.0.1:\(site.mainPort)\r\n\r\n")
    }

    private func post(_ site: VerifySite, _ body: String) -> String {
        exchange(site.mainPort, "POST /\(site.token)/result?run=x HTTP/1.1\r\nHost: 127.0.0.1:\(site.mainPort)\r\n"
            + "Origin: http://127.0.0.1:\(site.mainPort)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)")
    }

    private func waitUntil(_ seconds: Double = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            usleep(20_000)
        }
        return condition()
    }

    // MARK: Tests

    func testServesThePageTheScriptsAndTheFrame() throws {
        let (_, site) = try start()
        XCTAssertGreaterThan(site.mainPort, 0)
        XCTAssertGreaterThan(site.altPort, 0)
        XCTAssertNotEqual(site.mainPort, site.altPort)
        XCTAssertEqual(site.token.count, 32)
        XCTAssertEqual(site.frameToken.count, 32)
        XCTAssertNotEqual(site.token, site.frameToken)

        let served = get(site, "?run=x&alt=\(site.altPort)&lm=1795858629")
        XCTAssertTrue(served.hasPrefix("HTTP/1.1 200 OK\r\n"), served)
        XCTAssertTrue(served.hasSuffix(String(decoding: page, as: UTF8.self)))
        XCTAssertTrue(served.contains("Last-Modified: Sat, 28 Nov 2026 09:37:09 GMT"))
        XCTAssertTrue(get(site, "w.js").hasPrefix("HTTP/1.1 200 OK"))
        XCTAssertTrue(get(site, "t/start?run=x").hasPrefix("HTTP/1.1 204 "))
        XCTAssertTrue(exchange(site.mainPort, "GET /wrong/ HTTP/1.1\r\nHost: 127.0.0.1:\(site.mainPort)\r\n\r\n").hasPrefix("HTTP/1.1 404 "))
        XCTAssertTrue(exchange(site.mainPort, "GET /\(site.token)/ HTTP/1.1\r\nHost: evil.example\r\n\r\n").hasPrefix("HTTP/1.1 403 "))

        let frame = exchange(site.altPort, "GET /\(site.frameToken)/frame.html HTTP/1.1\r\nHost: localhost:\(site.altPort)\r\n\r\n")
        XCTAssertTrue(frame.hasPrefix("HTTP/1.1 200 OK"), frame)
        XCTAssertTrue(frame.contains("zcFrame"))
        // The frame's port serves nothing else and does not know the page's token; the page's port does not serve the frame.
        XCTAssertTrue(exchange(site.altPort, "GET /\(site.frameToken)/ HTTP/1.1\r\nHost: localhost:\(site.altPort)\r\n\r\n").hasPrefix("HTTP/1.1 404 "))
        XCTAssertTrue(exchange(site.altPort, "GET /\(site.token)/frame.html HTTP/1.1\r\nHost: localhost:\(site.altPort)\r\n\r\n").hasPrefix("HTTP/1.1 404 "))
        XCTAssertTrue(get(site, "frame.html").hasPrefix("HTTP/1.1 404 "))
    }

    func testTakesExactlyOneResult() throws {
        let results = Results()
        let (_, site) = try start(results)
        let body = #"{"main":{"zone":"Asia/Tokyo","offsetMinutes":-540}}"#
        XCTAssertTrue(post(site, body).hasPrefix("HTTP/1.1 204 "))
        XCTAssertTrue(waitUntil { results.all.count == 1 })
        XCTAssertEqual(results.all.first, Data(body.utf8))
        XCTAssertTrue(post(site, body).hasPrefix("HTTP/1.1 409 "))
        usleep(100_000)
        XCTAssertEqual(results.all.count, 1)
    }

    func testOnlyOneOfManySimultaneousResultsIsTaken() throws {
        let results = Results()
        let (_, site) = try start(results)
        let body = #"{"main":{"zone":"Asia/Tokyo","offsetMinutes":-540}}"#
        let answers = Results()
        let group = DispatchGroup()
        for _ in 0..<8 {
            group.enter()
            Thread.detachNewThread {
                answers.add(Data(self.post(site, body).prefix(12).utf8))
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
        let statuses = answers.all.map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(statuses.filter { $0 == "HTTP/1.1 204" }.count, 1, "\(statuses)")
        XCTAssertEqual(statuses.filter { $0 == "HTTP/1.1 409" }.count, 7, "\(statuses)")
        XCTAssertTrue(waitUntil { results.all.count == 1 })
        usleep(100_000)
        XCTAssertEqual(results.all.count, 1)
    }

    func testARequestThatArrivesInPiecesIsPutTogether() throws {
        let results = Results()
        let (_, site) = try start(results)
        let descriptor = try XCTUnwrap(connect(site.mainPort))
        defer { close(descriptor) }
        let body = #"{"main":{"zone":"Europe/Berlin","offsetMinutes":-60}}"#
        write("POST /\(site.token)/result HTTP/1.1\r\nHost: 127.0.0.1:\(site.mainPort)\r\n", to: descriptor)
        usleep(150_000)
        write("Origin: http://127.0.0.1:\(site.mainPort)\r\nContent-Length: \(body.utf8.count)\r\n\r\n", to: descriptor)
        usleep(150_000)
        write(String(body.prefix(10)), to: descriptor)
        usleep(150_000)
        write(String(body.dropFirst(10)), to: descriptor)
        XCTAssertTrue(readAll(descriptor).hasPrefix("HTTP/1.1 204 "))
        XCTAssertTrue(waitUntil { results.all.first == Data(body.utf8) })
    }

    func testASilentConnectionDelaysNobodyAndGetsNoAnswer() throws {
        let (_, site) = try start(requestSeconds: 1.5)
        let silent = try XCTUnwrap(connect(site.mainPort))
        defer { close(silent) }
        let half = try XCTUnwrap(connect(site.mainPort))
        defer { close(half) }
        write("GET /\(site.token)/ HTTP/1.1\r\nHost: 127.0", to: half)

        let started = Date()
        XCTAssertTrue(get(site, "w.js").hasPrefix("HTTP/1.1 200 OK"))
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.0, "served while two other connections say nothing")

        // Both give up without an answer once the time for a request is over.
        XCTAssertEqual(readAll(silent), "")
        XCTAssertEqual(readAll(half), "")
        XCTAssertLessThan(Date().timeIntervalSince(started), 4.5)
    }

    func testAClientThatLeavesEarlyDoesNoHarm() throws {
        let (_, site) = try start()
        for _ in 0..<20 {
            let descriptor = try XCTUnwrap(connect(site.mainPort))
            write("GET /\(site.token)/ HTTP/1.1\r\nHost: 127.0.0.1:\(site.mainPort)\r\n\r\n", to: descriptor)
            close(descriptor)                      // gone before the answer is written
        }
        usleep(200_000)
        XCTAssertTrue(get(site, "w.js").hasPrefix("HTTP/1.1 200 OK"), "the server is still there")
    }

    func testOversizedAndBrokenRequestsAreRefused() throws {
        let results = Results()
        let (_, site) = try start(results)
        XCTAssertTrue(exchange(site.mainPort, "garbage\r\n\r\n").hasPrefix("HTTP/1.1 400 "))
        let big = String(repeating: "a", count: VerifyHTTP.maxResultBytes + 10)
        XCTAssertTrue(post(site, "{\"x\":\"\(big)\"}").hasPrefix("HTTP/1.1 400 "))
        let endless = "GET /\(site.token)/ HTTP/1.1\r\nHost: 127.0.0.1:\(site.mainPort)\r\nX-Filler: "
            + String(repeating: "b", count: VerifyHTTP.maxRequestBytes + 100)
        XCTAssertTrue(exchange(site.mainPort, endless).hasPrefix("HTTP/1.1 400 "))
        XCTAssertTrue(results.all.isEmpty)
    }

    func testStopClosesBothPortsAndASecondStartIsRefused() throws {
        let (server, site) = try start()
        XCTAssertNil(server.start(), "one server, one site")
        XCTAssertTrue(get(site, "w.js").hasPrefix("HTTP/1.1 200 OK"))
        server.stop()
        server.stop()
        XCTAssertTrue(waitUntil(3) {
            let main = self.connect(site.mainPort), alt = self.connect(site.altPort)
            if let main = main { close(main) }
            if let alt = alt { close(alt) }
            return main == nil && alt == nil
        }, "nothing listens any more")
        XCTAssertNil(server.start(), "a stopped server stays stopped")
    }

    func testTwoServersAreIndependent() throws {
        let first = Results(), second = Results()
        let (_, a) = try start(first)
        let (_, b) = try start(second)
        XCTAssertNotEqual(a.token, b.token)
        XCTAssertNotEqual(a.mainPort, b.mainPort)
        // One server's token is worth nothing on the other.
        XCTAssertTrue(exchange(b.mainPort, "GET /\(a.token)/ HTTP/1.1\r\nHost: 127.0.0.1:\(b.mainPort)\r\n\r\n").hasPrefix("HTTP/1.1 404 "))
        XCTAssertTrue(post(a, "{\"n\":1}").hasPrefix("HTTP/1.1 204 "))
        XCTAssertTrue(waitUntil { first.all.count == 1 })
        XCTAssertTrue(second.all.isEmpty)
    }
}
