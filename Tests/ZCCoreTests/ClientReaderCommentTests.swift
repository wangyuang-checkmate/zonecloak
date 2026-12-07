import XCTest

/// The macOS layer does not compile on the machines that run these tests, so nothing there checks
/// that what its comments name exists. The header of `ClientReader` named `ClientFacts.observe`
/// after the code had moved to `ClientFacts.discover` (second review round of 0.3.1): a reader
/// following the comment ended at a function that does not give the interface that was believed.
final class ClientReaderCommentTests: XCTestCase {
    func testTheHeaderOfClientReaderNamesTheFunctionsItCalls() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ZCMac/AgentSystem.swift")
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let start = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("public final class ClientReader") })
        let end = try XCTUnwrap(lines[start...].firstIndex { $0 == "}" })
        let body = lines[start...end].joined(separator: "\n")
        let header = lines[..<start].reversed().prefix { $0.hasPrefix("///") }.joined(separator: "\n")
        XCTAssertFalse(header.isEmpty)

        // Every `ClientFacts.name` between backticks in the header.
        var named: [String] = []
        for piece in header.components(separatedBy: "`") where piece.hasPrefix("ClientFacts.") {
            named.append(String(piece.dropFirst("ClientFacts.".count).prefix { $0.isLetter }))
        }
        XCTAssertFalse(named.isEmpty, "the header says where the discovery is done")
        for name in named {
            XCTAssertTrue(body.contains("ClientFacts.\(name)("), "the header names ClientFacts.\(name), which ClientReader does not call")
        }
    }
}
