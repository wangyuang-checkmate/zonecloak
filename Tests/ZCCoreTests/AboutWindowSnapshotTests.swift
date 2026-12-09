import Foundation
import XCTest
@testable import ZCCore

/// The About window as text, in both languages, against `Tests/Snapshots/about-<lang>.txt`.
/// The name contains "WindowSnapshotTests", so the usual
/// `ZC_RECORD_SNAPSHOTS=1 swift test --filter WindowSnapshotTests` records it with the others;
/// read the difference in `git diff Tests/Snapshots` before committing it.
final class AboutWindowSnapshotTests: XCTestCase {
    private static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Snapshots", isDirectory: true)

    private static func text(_ language: Language) -> String {
        // A release build that states its repository, and a development build that does not.
        let release = AboutContent.build(language: language, version: "0.4.2", build: "412", repository: "owner/zonecloak",
                                         canCheckForUpdates: true)
        let development = AboutContent.build(language: language, version: "0.4.2-dev", build: nil, repository: nil,
                                             canCheckForUpdates: false)
        return "=== release ===\n" + release.render().joined(separator: "\n") + "\n\n"
            + "=== development ===\n" + development.render().joined(separator: "\n") + "\n"
    }

    func testTheAboutWindowReadsAsRecorded() throws {
        for (language, name) in [(Language.en, "about-en.txt"), (Language.zhHans, "about-zh.txt")] {
            let url = AboutWindowSnapshotTests.directory.appendingPathComponent(name)
            let made = AboutWindowSnapshotTests.text(language)
            if ProcessInfo.processInfo.environment["ZC_RECORD_SNAPSHOTS"] == "1" {
                try made.write(to: url, atomically: true, encoding: .utf8)
                continue
            }
            let recorded = try String(contentsOf: url, encoding: .utf8)
            let have = made.split(separator: "\n", omittingEmptySubsequences: false)
            let want = recorded.split(separator: "\n", omittingEmptySubsequences: false)
            if let at = Array(zip(have, want)).firstIndex(where: { $0 != $1 }) ?? (have.count == want.count ? nil : min(have.count, want.count)) {
                XCTFail("\(name), line \(at + 1):\n  now:      \(at < have.count ? String(have[at]) : "(nothing)")\n"
                        + "  recorded: \(at < want.count ? String(want[at]) : "(nothing)")")
            }
        }
    }
}
