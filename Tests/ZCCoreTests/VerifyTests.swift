import XCTest
@testable import ZCCore

final class VerifyTests: XCTestCase {
    private let site = VerifySite(token: "0123456789abcdef0123456789abcdef", frameToken: "fedcba9876543210fedcba9876543210",
                                  mainPort: 49200, altPort: 49201, page: Data("<!doctype html><title>verify</title>".utf8))
    private let framePath = "/fedcba9876543210fedcba9876543210/"

    private func request(_ method: String, _ target: String, host: String? = nil, origin: String? = nil, body: String = "",
                         extra: [String] = []) -> Data {
        var lines = ["\(method) \(target) HTTP/1.1", "Host: \(host ?? "127.0.0.1:49200")"]
        if let origin = origin { lines.append("Origin: \(origin)") }
        if method == "POST" { lines.append("Content-Length: \(body.utf8.count)") }
        lines.append(contentsOf: extra)
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n" + body).utf8)
    }

    private func reply(_ data: Data, role: VerifyRole = .main, taken: Bool = false) -> VerifyReply {
        VerifyHTTP.reply(to: data, role: role, site: site, resultTaken: taken)
    }

    private func status(_ reply: VerifyReply) -> Int {
        let line = String(decoding: reply.response.prefix(12), as: UTF8.self)
        return Int(line.dropFirst(9).prefix(3)) ?? 0
    }

    private func headers(_ reply: VerifyReply) -> String {
        let text = String(decoding: reply.response, as: UTF8.self)
        return text.components(separatedBy: "\r\n\r\n").first ?? ""
    }

    private var path: String { "/\(site.token)/" }

    func testPageIsServedOnlyUnderTheTokenAndForTheRightHost() {
        let page = reply(request("GET", path + "?run=x&alt=49201&lm=1795858629"))
        XCTAssertEqual(status(page), 200)
        XCTAssertTrue(page.response.suffix(site.page.count) == site.page)
        XCTAssertTrue(headers(page).contains("Last-Modified: Sat, 28 Nov 2026 09:37:09 GMT"), headers(page))
        XCTAssertTrue(headers(page).contains("frame-src http://localhost:49201"))
        XCTAssertTrue(headers(page).contains("Cache-Control: no-store"))

        XCTAssertEqual(status(reply(request("GET", "/"))), 404)
        XCTAssertEqual(status(reply(request("GET", "/wrongtoken/"))), 404)
        XCTAssertEqual(status(reply(request("GET", "/" + site.token))), 404, "the token is a directory, not a prefix")
        XCTAssertEqual(status(reply(request("GET", path, host: "localhost:49200"))), 403)
        XCTAssertEqual(status(reply(request("GET", path, host: "evil.example"))), 403)
        XCTAssertEqual(status(reply(request("GET", path, host: "127.0.0.1:49201"))), 403)
    }

    func testNoAnswerCarriesACORSHeader() {
        for data in [request("GET", path), request("GET", path + "w.js"), request("GET", "/nope"),
                     request("POST", path + "result", origin: "http://127.0.0.1:49200", body: "{}")] {
            XCTAssertFalse(headers(reply(data)).lowercased().contains("access-control"), headers(reply(data)))
        }
    }

    func testScriptsAndBeacons() {
        XCTAssertEqual(status(reply(request("GET", path + "w.js"))), 200)
        XCTAssertEqual(status(reply(request("GET", path + "sw.js"))), 200)
        XCTAssertEqual(status(reply(request("GET", path + "t/start?run=x"))), 204)
        XCTAssertEqual(status(reply(request("GET", path + "secret.txt"))), 404)
        XCTAssertEqual(status(reply(request("GET", path + "../etc/passwd"))), 404)
        XCTAssertEqual(status(reply(request("DELETE", path))), 405)
    }

    func testFrameComesOnlyFromTheOtherOrigin() {
        let frame = reply(request("GET", framePath + "frame.html", host: "localhost:49201"), role: .alt)
        XCTAssertEqual(status(frame), 200)
        XCTAssertEqual(status(reply(request("GET", framePath + "frame.html"), role: .alt)), 403, "the frame server answers to localhost only")
        XCTAssertEqual(status(reply(request("GET", framePath, host: "localhost:49201"), role: .alt)), 404, "it serves nothing but the frame")
        XCTAssertEqual(status(reply(request("POST", framePath + "result", host: "localhost:49201", origin: "http://localhost:49201", body: "{}"), role: .alt)), 405)
    }

    func testTheFrameHasATokenOfItsOwn() {
        // The frame is fetched from the name "localhost", which need not end at this server:
        // somebody else on the Mac can listen on the other loopback address of the same port.
        // What goes to that name must not be the token that delivers the result.
        XCTAssertEqual(status(reply(request("GET", path + "frame.html", host: "localhost:49201"), role: .alt)), 404,
                       "the page's token opens nothing on the frame's port")
        XCTAssertEqual(status(reply(request("GET", framePath), role: .main)), 404, "and the frame's token opens nothing on the page's port")
        XCTAssertEqual(status(reply(request("POST", framePath + "result", origin: "http://127.0.0.1:49200", body: "{}"), role: .main)), 404,
                       "least of all does it deliver a result")
        XCTAssertFalse(site.pageURL(run: "doctor", lastModified: 1).contains("localhost"))
    }

    func testOneResultFromThePagesOwnOrigin() {
        let body = #"{"main":{"zone":"Asia/Tokyo","offsetMinutes":-540}}"#
        let good = reply(request("POST", path + "result?run=x", origin: "http://127.0.0.1:49200", body: body))
        XCTAssertEqual(status(good), 204)
        XCTAssertEqual(good.result, Data(body.utf8))
        XCTAssertTrue(headers(good).contains("Clear-Site-Data: \"storage\""))

        XCTAssertEqual(status(reply(request("POST", path + "result", body: body))), 403, "no Origin")
        XCTAssertEqual(status(reply(request("POST", path + "result", origin: "http://localhost:49201", body: body))), 403)
        XCTAssertEqual(status(reply(request("POST", path + "result", origin: "http://evil.example", body: body))), 403)
        let second = reply(request("POST", path + "result", origin: "http://127.0.0.1:49200", body: body), taken: true)
        XCTAssertEqual(status(second), 409)
        XCTAssertNil(second.result)
        XCTAssertEqual(status(reply(request("POST", path + "other", origin: "http://127.0.0.1:49200", body: body))), 404)
        XCTAssertEqual(status(reply(request("POST", path + "result", origin: "http://127.0.0.1:49200", body: "[1,2]"))), 400)
        XCTAssertEqual(status(reply(request("POST", path + "result", origin: "http://127.0.0.1:49200", body: "not json"))), 400)
    }

    func testSizeLimitsAndBrokenRequests() {
        let big = String(repeating: "a", count: VerifyHTTP.maxResultBytes + 1)
        let oversized = request("POST", path + "result", origin: "http://127.0.0.1:49200", body: "{\"x\":\"\(big)\"}")
        XCTAssertEqual(VerifyHTTP.progress(of: oversized), .invalid)
        XCTAssertEqual(status(reply(oversized)), 400)
        XCTAssertEqual(VerifyHTTP.progress(of: Data("GET /x HTTP/1.1\r\nHost: a".utf8)), .incomplete)
        XCTAssertEqual(VerifyHTTP.progress(of: Data(repeating: 0x41, count: VerifyHTTP.maxRequestBytes + 1)), .invalid)
        XCTAssertEqual(VerifyHTTP.progress(of: Data("garbage\r\n\r\n".utf8)), .invalid)
        let partial = Data("POST \(path)result HTTP/1.1\r\nHost: 127.0.0.1:49200\r\nContent-Length: 10\r\n\r\n{\"a\"".utf8)
        XCTAssertEqual(VerifyHTTP.progress(of: partial), .incomplete)
        // The same header twice is not interpreted.
        XCTAssertEqual(status(reply(request("GET", path, extra: ["Host: 127.0.0.1:49200"]))), 400)
        XCTAssertEqual(VerifyHTTP.progress(of: request("GET", path)), .complete)
    }

    func testTokensAndAddresses() {
        let a = VerifySite.makeToken(), b = VerifySite.makeToken()
        XCTAssertEqual(a.count, 32)
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(a.allSatisfy { $0.isHexDigit })
        XCTAssertEqual(site.pageURL(run: "doctor", lastModified: 1_795_858_629),
                       "http://127.0.0.1:49200/0123456789abcdef0123456789abcdef/?run=doctor&alt=49201&ft=fedcba9876543210fedcba9876543210&lm=1795858629")
    }

    // MARK: Judging what the page saw

    private func result(main: String, worker: String? = nil, native: Int?, mainOffset: Int = -540) -> Data {
        var object: [String: Any] = ["main": ["zone": main, "offsetMinutes": mainOffset], "early": ["zone": main, "offsetMinutes": mainOffset]]
        var workers: [String: Any] = ["shared": ["unsupported": true]]
        if let worker = worker { workers["dedicated"] = ["zone": worker, "offsetMinutes": -540] }
        object["workers"] = workers
        object["native"] = native.map { ["lastModifiedOffsetMinutes": $0] } ?? [:]
        object["userAgent"] = "something"
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    private func check(_ data: Data?) -> DoctorCheck {
        VerifyEvaluator.browserCheck(name: "Chrome", result: data, target: "Asia/Tokyo", targetOffsetSeconds: 32400, real: "Asia/Shanghai")
    }

    func testABrowserThatFollowsPasses() {
        let passed = check(result(main: "Asia/Tokyo", worker: "Asia/Tokyo", native: -540))
        XCTAssertEqual(passed.verdict, .pass)
        XCTAssertEqual(passed.subject, "Chrome")
        XCTAssertEqual(passed.facts, ["first-script=target", "main=target", "worker=target", "native=target"])
    }

    func testAnEnginesOwnNameForTheZoneStillCounts() {
        let kyiv = VerifyEvaluator.browserCheck(name: "Chrome", result: result(main: "Europe/Kiev", native: -120, mainOffset: -120),
                                                target: "Europe/Kyiv", targetOffsetSeconds: 7200, real: "Asia/Shanghai")
        XCTAssertEqual(kyiv.verdict, .pass)
    }

    func testAnyChannelShowingTheRealZoneFails() {
        XCTAssertEqual(check(result(main: "Asia/Tokyo", worker: "Asia/Shanghai", native: -540)).verdict, .fail)
        XCTAssertEqual(check(result(main: "Asia/Shanghai", worker: "Asia/Shanghai", native: -480, mainOffset: -480)).verdict, .fail)
        XCTAssertEqual(check(result(main: "Asia/Tokyo", worker: "Asia/Tokyo", native: -480)).verdict, .fail, "the engine itself is not in the target zone")
    }

    func testAPageLevelOverrideIsReportedNotBlamed() {
        let overridden = check(result(main: "America/New_York", worker: "Asia/Tokyo", native: -540, mainOffset: 300))
        XCTAssertEqual(overridden.verdict, .pass, "an extension changed what the page sees; the process is still right")
        XCTAssertTrue(overridden.facts.contains("page-level-override-present"))
        XCTAssertTrue(overridden.facts.contains("main=other"))
    }

    func testNoResultOrNoNativeChannelIsInconclusive() {
        XCTAssertEqual(check(nil).verdict, .inconclusive)
        XCTAssertEqual(check(Data("not json".utf8)).verdict, .inconclusive)
        XCTAssertEqual(check(result(main: "Asia/Tokyo", native: nil)).verdict, .inconclusive)
    }

    func testTheReportNeverNamesTheRealZone() {
        let report = DoctorReport(toolVersion: "0.1.0", osVersion: "27.3", osBuild: "X", architecture: "arm64", sip: .enabled,
                                  aboveTested: true, checks: [check(result(main: "Asia/Shanghai", worker: "Asia/Shanghai", native: -480, mainOffset: -480))])
        for language in Language.allCases {
            XCTAssertFalse(report.render(language).contains("Shanghai"))
        }
    }

    // MARK: Browsers

    func testBrowserArgumentsAreTheOnesTheExperimentsUsed() throws {
        XCTAssertEqual(VerifyBrowser.all.map(\.bundleID), ["com.google.Chrome", "com.microsoft.edgemac", "org.mozilla.firefox", "com.apple.Safari"])
        let chrome = VerifyBrowser.all[0], firefox = VerifyBrowser.all[2], safari = VerifyBrowser.all[3]
        XCTAssertEqual(chrome.arguments(profile: "/tmp/a b/p"),
                       ["--user-data-dir=/tmp/a b/p", "--no-first-run", "--no-default-browser-check", "--use-mock-keychain",
                        "--disable-search-engine-choice-screen"])
        XCTAssertEqual(VerifyBrowser.all[1].arguments(profile: "/p"), chrome.arguments(profile: "/p"))
        XCTAssertEqual(firefox.arguments(profile: "/tmp/p"), ["-profile", "/tmp/p", "-no-remote"])
        XCTAssertTrue(safari.arguments(profile: "/tmp/p").isEmpty)
        XCTAssertTrue(chrome.hasOwnProfile && firefox.hasOwnProfile)
        XCTAssertFalse(safari.hasOwnProfile, "Safari is only checked while it is not running")

        XCTAssertTrue(chrome.profileFiles.isEmpty && safari.profileFiles.isEmpty)
        let userJS = try XCTUnwrap(firefox.profileFiles["user.js"])
        // The same file ci/spike.sh writes for the experiments.
        let script = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("ci/spike.sh"), encoding: .utf8)
        let lines = userJS.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 8)
        for line in lines { XCTAssertTrue(script.contains(line), line) }
        XCTAssertEqual(script.components(separatedBy: "user_pref(").count - 1, lines.count, "the experiments set nothing more")
    }
}
