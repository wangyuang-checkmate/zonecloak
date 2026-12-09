import Foundation
import XCTest
@testable import ZCCore

/// Every sample as text, in both languages, against the copy recorded in `Tests/Snapshots`: each
/// sample on the page it is about, every page of two of them, and the status menu of each. A
/// change to what the window or the menu says shows up here as a difference to read.
///
/// To accept a change: `ZC_RECORD_SNAPSHOTS=1 swift test --filter WindowSnapshotTests`, then read
/// the difference in `git diff Tests/Snapshots` before committing it.
final class WindowSnapshotTests: XCTestCase {
    private static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Snapshots", isDirectory: true)

    private static var recording: Bool { ProcessInfo.processInfo.environment["ZC_RECORD_SNAPSHOTS"] == "1" }

    /// The pages shown: each sample on its own page; every page of a sample in use and of one that
    /// is frozen.
    private static func shown() -> [(name: String, page: WindowPage)] {
        var all = WindowSamples.names.map { ($0, WindowSamples.page($0)) }
        for name in ["configured", "frozen"] {
            for page in WindowPage.allCases where page != WindowSamples.page(name) { all.append((name, page)) }
        }
        // 0.4.3: the rows a state changes on the other pages (Restart on the Apps page, following
        // paused, a copy that is not installed).
        all += [("needsRestart", .apps), ("stoppedFollowing", .zone), ("notInstalled", .apps), ("notInstalled", .settings),
                ("environmentFound", .settings)]
        return all
    }

    private static func windowText(_ language: Language) -> String {
        shown().map { item in
            let content = WindowSamples.content(item.name, page: item.page, language: language)
            return "=== \(item.name) · \(item.page.rawValue) ===\n" + (content?.render().joined(separator: "\n") ?? "(no sample)") + "\n"
        }.joined(separator: "\n")
    }

    private static func menuText(_ language: Language) -> String {
        WindowSamples.names.map { name in
            let items = WindowSamples.menu(name, language: language) ?? []
            let status = WindowSamples.menuStatus(name, language: language).map { "(glyph: \($0.state.rawValue)\($0.mark))\n" } ?? ""
            return "=== \(name) ===\n" + status + MenuModel.render(items).joined(separator: "\n") + "\n"
        }.joined(separator: "\n")
    }

    /// The text cut into its "=== name ===" parts.
    private static func parts(_ text: String) -> [(name: String, body: String)] {
        var found: [(String, String)] = []
        var name: String?
        var body: [Substring] = []
        func close() { if let name = name { found.append((name, body.joined(separator: "\n"))) } }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("=== ") && line.hasSuffix(" ===") {
                close()
                name = String(line.dropFirst(4).dropLast(4))
                body = []
            } else {
                body.append(line)
            }
        }
        close()
        return found
    }

    private func compare(_ file: String, _ made: String, file path: StaticString = #filePath, line: UInt = #line) throws {
        let url = WindowSnapshotTests.directory.appendingPathComponent(file)
        if WindowSnapshotTests.recording {
            try FileManager.default.createDirectory(at: WindowSnapshotTests.directory, withIntermediateDirectories: true)
            try made.write(to: url, atomically: true, encoding: .utf8)
            return
        }
        let recorded = try String(contentsOf: url, encoding: .utf8)
        let want = WindowSnapshotTests.parts(recorded)
        let have = WindowSnapshotTests.parts(made)
        XCTAssertEqual(have.map(\.name), want.map(\.name), "\(file): the samples and pages shown", file: path, line: line)
        for (mine, theirs) in zip(have, want) where mine.body != theirs.body {
            let a = mine.body.split(separator: "\n", omittingEmptySubsequences: false)
            let b = theirs.body.split(separator: "\n", omittingEmptySubsequences: false)
            let at = Array(zip(a, b)).firstIndex { $0 != $1 } ?? min(a.count, b.count)
            XCTFail("\(file) \(mine.name), line \(at + 1):\n  now:      \(at < a.count ? String(a[at]) : "(nothing)")\n"
                    + "  recorded: \(at < b.count ? String(b[at]) : "(nothing)")", file: path, line: line)
        }
    }

    func testTheWindowReadsAsRecorded() throws {
        try compare("window-en.txt", WindowSnapshotTests.windowText(.en))
        try compare("window-zh.txt", WindowSnapshotTests.windowText(.zhHans))
    }

    func testTheMenuReadsAsRecorded() throws {
        try compare("menu-en.txt", WindowSnapshotTests.menuText(.en))
        try compare("menu-zh.txt", WindowSnapshotTests.menuText(.zhHans))
    }

    func testTheRecordingIsNotLeftOn() {
        XCTAssertFalse(WindowSnapshotTests.recording, "ZC_RECORD_SNAPSHOTS=1 records instead of comparing: never in CI")
    }
}
