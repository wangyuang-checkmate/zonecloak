import XCTest
@testable import ZCCore

final class ProcArgsTests: XCTestCase {

    /// Builds a KERN_PROCARGS2 buffer the way the kernel lays it out.
    private func buffer(argc: Int32? = nil, path: String = "/Applications/App.app/Contents/MacOS/App",
                        padding: Int = 3, args: [String], env: [String]?, trailing: [UInt8] = []) -> [UInt8] {
        var out: [UInt8] = []
        let count = UInt32(bitPattern: argc ?? Int32(args.count))
        out += [UInt8(count & 0xff), UInt8((count >> 8) & 0xff), UInt8((count >> 16) & 0xff), UInt8((count >> 24) & 0xff)]
        out += Array(path.utf8) + [0]
        out += [UInt8](repeating: 0, count: padding)
        for a in args { out += Array(a.utf8) + [0] }
        for e in env ?? [] { out += Array(e.utf8) + [0] }
        out += trailing
        return out
    }

    func testOrdinaryProcessWithTZ() {
        let parsed = ProcArgs.parse(buffer(args: ["/Applications/App.app/Contents/MacOS/App"],
                                           env: ["HOME=/Users/x", "TZ=Asia/Tokyo", "__XPC_TZ=Asia/Tokyo", "PATH=/usr/bin"]))
        XCTAssertEqual(parsed?.executablePath, "/Applications/App.app/Contents/MacOS/App")
        XCTAssertEqual(parsed?.argv, ["/Applications/App.app/Contents/MacOS/App"])
        XCTAssertEqual(parsed?.extraArgs, [])
        XCTAssertEqual(parsed?.environment, .readable(tz: "Asia/Tokyo", hasTZFILE: false))
        XCTAssertEqual(parsed?.xpcTZ, "Asia/Tokyo")
    }

    func testReadableEnvironmentWithoutTZ() {
        let parsed = ProcArgs.parse(buffer(args: ["app"], env: ["HOME=/Users/x", "PATH=/usr/bin"]))
        XCTAssertEqual(parsed?.environment, .readable(tz: nil, hasTZFILE: false))
        XCTAssertNil(parsed?.xpcTZ)
    }

    func testNothingAfterArgvMeansUnreadableNotNoTZ() {
        // What the kernel returns for a restricted target when SIP is on: the copy ends after argv.
        let parsed = ProcArgs.parse(buffer(args: ["app", "--flag"], env: nil))
        XCTAssertEqual(parsed?.argv, ["app", "--flag"])
        XCTAssertEqual(parsed?.environment, .unreadable)
        XCTAssertNil(parsed?.xpcTZ)
    }

    func testOnlyZeroPaddingAfterArgvIsStillUnreadable() {
        let parsed = ProcArgs.parse(buffer(args: ["app"], env: nil, trailing: [0, 0, 0, 0]))
        XCTAssertEqual(parsed?.environment, .unreadable)
    }

    func testTZFILEIsReported() {
        let parsed = ProcArgs.parse(buffer(args: ["app"], env: ["TZFILE=/usr/share/zoneinfo/UTC", "TZ=Asia/Tokyo"]))
        XCTAssertEqual(parsed?.environment, .readable(tz: "Asia/Tokyo", hasTZFILE: true))
    }

    func testNamesThatOnlyStartWithTZAreNotTZ() {
        let parsed = ProcArgs.parse(buffer(args: ["app"], env: ["TZDIR=/usr/share/zoneinfo", "TZX=1", "MYTZ=Europe/Paris"]))
        XCTAssertEqual(parsed?.environment, .readable(tz: nil, hasTZFILE: false))
    }

    func testFirstDuplicateWinsLikeGetenv() {
        let parsed = ProcArgs.parse(buffer(args: ["app"], env: ["TZ=Asia/Tokyo", "TZ=Europe/Paris"]))
        XCTAssertEqual(parsed?.environment, .readable(tz: "Asia/Tokyo", hasTZFILE: false))
    }

    func testEmptyValueIsKeptAsEmpty() {
        let parsed = ProcArgs.parse(buffer(args: ["app"], env: ["TZ=", "A=b"]))
        XCTAssertEqual(parsed?.environment, .readable(tz: "", hasTZFILE: false))
    }

    func testExtraArgumentsAndEmptyStringArgument() {
        let parsed = ProcArgs.parse(buffer(args: ["chrome", "--user-data-dir=/tmp/p", "", "--restore-last-session"], env: ["A=b"]))
        XCTAssertEqual(parsed?.extraArgs, ["--user-data-dir=/tmp/p", "", "--restore-last-session"])
        XCTAssertEqual(parsed?.environment, .readable(tz: nil, hasTZFILE: false))
    }

    func testPaddingOfAnyLengthAfterThePath() {
        for padding in [0, 1, 7, 64] {
            let parsed = ProcArgs.parse(buffer(padding: padding, args: ["app", "x"], env: ["TZ=UTC"]))
            XCTAssertEqual(parsed?.argv, ["app", "x"], "padding \(padding)")
            XCTAssertEqual(parsed?.environment, .readable(tz: "UTC", hasTZFILE: false), "padding \(padding)")
        }
    }

    func testEnvironmentEndsAtTheFirstEmptyString() {
        // Zero padding and further strings (for example the kernel's own "apple" strings) follow the environment.
        var tail: [UInt8] = [0, 0]
        tail += Array("TZ=Should/NotBeRead".utf8) + [0]
        let parsed = ProcArgs.parse(buffer(args: ["app"], env: ["A=b"], trailing: tail))
        XCTAssertEqual(parsed?.environment, .readable(tz: nil, hasTZFILE: false))
    }

    func testMalformedBuffersAreRejectedWithoutCrashing() {
        XCTAssertNil(ProcArgs.parse([]))
        XCTAssertNil(ProcArgs.parse([1, 0, 0]))
        XCTAssertNil(ProcArgs.parse([1, 0, 0, 0]))
        // argc announces more arguments than there are strings.
        XCTAssertNil(ProcArgs.parse(buffer(argc: 5, args: ["app"], env: nil)))
        // Negative argc.
        XCTAssertNil(ProcArgs.parse(buffer(argc: -1, args: ["app"], env: nil)))
        // No terminator after the path.
        XCTAssertNil(ProcArgs.parse([1, 0, 0, 0] + Array("/bin/app".utf8)))
    }

    func testLastStringWithoutTerminatorIsStillRead() {
        var bytes = buffer(args: ["app"], env: ["A=b"])
        bytes += Array("TZ=Asia/Tokyo".utf8)  // the copy was cut exactly at the end of the data
        XCTAssertEqual(ProcArgs.parse(bytes)?.environment, .readable(tz: "Asia/Tokyo", hasTZFILE: false))
    }

    func testInvalidUTF8IsDecodedLossily() {
        var bytes = buffer(args: ["app"], env: nil)
        bytes += [0xff, 0xfe, UInt8(ascii: "="), 0xc3, 0x28, 0]
        bytes += Array("TZ=Asia/Tokyo".utf8) + [0]
        let parsed = ProcArgs.parse(bytes)
        XCTAssertEqual(parsed?.environment, .readable(tz: "Asia/Tokyo", hasTZFILE: false))
    }

    func testVeryLongValues() {
        let long = String(repeating: "x", count: 100_000)
        let parsed = ProcArgs.parse(buffer(args: ["app", long], env: ["BIG=\(long)", "TZ=UTC"]))
        XCTAssertEqual(parsed?.argv.last?.count, 100_000)
        XCTAssertEqual(parsed?.environment, .readable(tz: "UTC", hasTZFILE: false))
    }
}
