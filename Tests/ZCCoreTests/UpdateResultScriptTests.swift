import XCTest
@testable import ZCCore

/// The result file of an update has ONE definition: what the update script writes
/// (`scripts/install.sh.in`, its update part). The agent and the helper read and write exactly
/// that text. These tests build the text as the script's `printf` does, from the script's own
/// words, and hold the Swift parser to it; `ci/tests/test_scripts.py` holds a result the script
/// really wrote (on its fake Mac) to the same pattern as `swiftAccepts` below.
final class UpdateResultScriptTests: XCTestCase {
    private let digest = String(repeating: "5e", count: 32)
    private let t0: Timestamp = 1_800_000_000

    /// The pattern of every text `UpdateResult.parse` accepts, character for character the one in
    /// `ci/tests/test_scripts.py` (`SWIFT_UPDATE_RESULT`, matched there in full as here).
    static let swiftAccepts = #"zonecloak-update 1\nversion=(?:0|[1-9][0-9]{0,3})\.(?:0|[1-9][0-9]{0,3})\.(?:0|[1-9][0-9]{0,3})\nsha256=[0-9a-f]{64}\n(?:outcome=installed\nreason=none|outcome=(?:rolled-back|failed)\nreason=(?!none\n)[a-z][a-z-]{0,39})\ntime=(?:0|[1-9][0-9]{0,11})\n"#

    private static var script: String {
        get throws {
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            return try String(contentsOf: root.appendingPathComponent("scripts/install.sh.in"), encoding: .utf8)
        }
    }

    /// The text as the script makes it: `r_result="$(printf '%s\n' LINE…)"` drops the last line
    /// feed, and `r_write` puts it back with `printf '%s\n' "$3"`.
    private func scriptText(version: String, sha: String, outcome: String, reason: String, time: String) -> Data {
        let made = ["zonecloak-update 1", "version=\(version)", "sha256=\(sha)", "outcome=\(outcome)", "reason=\(reason)", "time=\(time)"]
            .map { $0 + "\n" }.joined()
        var captured = made
        while captured.hasSuffix("\n") { captured.removeLast() }
        return Data((captured + "\n").utf8)
    }

    private func matchesInFull(_ data: Data) throws -> Bool {
        let regex = try NSRegularExpression(pattern: UpdateResultScriptTests.swiftAccepts)
        let text = String(decoding: data, as: UTF8.self)
        let whole = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, options: [.anchored], range: whole)?.range == whole
    }

    /// The script's own test holds what the script really writes to this very pattern.
    func testTheScriptsTestHoldsItsResultToThisPattern() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let tests = try String(contentsOf: root.appendingPathComponent("ci/tests/test_scripts.py"), encoding: .utf8)
        XCTAssertTrue(tests.contains("SWIFT_UPDATE_RESULT = re.compile(\n    r\"" + UpdateResultScriptTests.swiftAccepts + "\")"))
        XCTAssertTrue(tests.contains("SWIFT_UPDATE_RESULT.fullmatch("))
    }

    /// The script writes these lines and no others; a change there must be made here too.
    func testTheScriptWritesTheResultAsThisVersionReadsIt() throws {
        let script = try UpdateResultScriptTests.script
        XCTAssertTrue(script.contains(#"r_result="$(printf '%s\n' 'zonecloak-update 1' "version=$r_result_version" "sha256=$r_result_sha" \"#),
                      "the script's printf of the result")
        XCTAssertTrue(script.contains(#""outcome=$r_outcome" "reason=$r_reason" "time=$r_time")""#))
        XCTAssertTrue(script.contains(#"printf '%s\n' "$3" >"$r_new""#), "r_write ends the text with one line feed")
        // Every reason the script can name is a word this version knows, and means what it says.
        let assigned = try NSRegularExpression(pattern: #"r_reason=([a-z][a-z-]*)"#)
        let range = NSRange(script.startIndex..., in: script)
        var words = Set<String>()
        for match in assigned.matches(in: script, range: range) {
            if let word = Range(match.range(at: 1), in: script) { words.insert(String(script[word])) }
        }
        XCTAssertEqual(words, ["none", "check", "helper-files", "app-management", "app-swap", "helper-start", "agent-restart", "interrupted"])
        let meaning: [String: UpdateFailureWord] = [
            "check": .notPrepared, "helper-files": .helperNotReplaced, "app-management": .appManagement, "app-swap": .appNotReplaced,
            "helper-start": .helperNotStarted, "agent-restart": .agentNotStarted, "interrupted": .interrupted,
        ]
        for outcome in ["installed", "rolled-back", "failed"] {
            for reason in words.sorted() {
                let data = scriptText(version: "0.4.1", sha: digest, outcome: outcome, reason: reason, time: "1800000000")
                let parsed = UpdateResult.parse(data)
                XCTAssertEqual(parsed != nil, try matchesInFull(data), "\(outcome) \(reason)")
                switch (outcome, reason) {
                case ("installed", "none"):
                    XCTAssertEqual(parsed?.outcome, .installed)
                case ("installed", _), (_, "none"):
                    XCTAssertNil(parsed, "the script never writes \(outcome) with \(reason)")
                default:
                    let word = try XCTUnwrap(meaning[reason], reason)
                    XCTAssertEqual(parsed?.outcome, outcome == "failed" ? .failed(word) : .rolledBack(word), "\(outcome) \(reason)")
                    XCTAssertEqual(word.resultWord, reason)
                }
                if let parsed = parsed {
                    XCTAssertEqual(parsed.version, ReleaseVersion("0.4.1"))
                    XCTAssertEqual(parsed.zipSHA256, digest)
                    XCTAssertEqual(parsed.at, t0)
                    XCTAssertEqual(parsed.encoded(), data, "written back exactly as the script writes it")
                }
            }
            // What was handed over was not a version or a checksum: the script leaves them empty,
            // and there is nothing this version could settle with that.
            for (version, sha) in [("", digest), ("0.4.1", ""), ("", "")] {
                let data = scriptText(version: version, sha: sha, outcome: outcome, reason: outcome == "installed" ? "none" : "check", time: "1800000000")
                XCTAssertNil(UpdateResult.parse(data))
                XCTAssertFalse(try matchesInFull(data))
            }
            // The script writes 0 when it cannot read the clock.
            let zero = scriptText(version: "0.4.1", sha: digest, outcome: outcome, reason: outcome == "installed" ? "none" : "app-swap", time: "0")
            XCTAssertEqual(UpdateResult.parse(zero)?.at, 0)
            XCTAssertTrue(try matchesInFull(zero))
        }
    }

    /// The helper's own word for a job that died, and every other word, read back as written; and
    /// the pattern says yes to exactly what the parser says yes to.
    func testEveryResultThisVersionWritesIsOneTheScriptsGrammarAllows() throws {
        var outcomes: [UpdateResult.Outcome] = [.installed]
        outcomes += UpdateFailureWord.allCases.map { .rolledBack($0) }
        outcomes += UpdateFailureWord.allCases.map { .failed($0) }
        for outcome in outcomes {
            let result = try XCTUnwrap(UpdateResult(version: ReleaseVersion("12.0.9")!, zipSHA256: digest, outcome: outcome, at: t0 + 0.4))
            let data = result.encoded()
            XCTAssertTrue(try matchesInFull(data), String(decoding: data, as: UTF8.self))
            XCTAssertEqual(UpdateResult.parse(data), result)
        }
        XCTAssertEqual(UpdateFailureWord(resultWord: "timed-out"), .timedOut)
        XCTAssertEqual(UpdateFailureWord.timedOut.resultWord, "timed-out")
        let died = try XCTUnwrap(UpdateResult(version: ReleaseVersion("0.4.1")!, zipSHA256: digest, outcome: .failed(.timedOut), at: t0))
        XCTAssertEqual(String(decoding: died.encoded(), as: UTF8.self),
                       "zonecloak-update 1\nversion=0.4.1\nsha256=\(digest)\noutcome=failed\nreason=timed-out\ntime=1800000000\n")
        // Words are distinct both ways.
        XCTAssertEqual(Set(UpdateFailureWord.allCases.map(\.resultWord)).count, UpdateFailureWord.allCases.count)
        for word in UpdateFailureWord.allCases { XCTAssertEqual(UpdateFailureWord(resultWord: word.resultWord), word) }

        // Near misses: the pattern and the parser agree on each.
        let good = "zonecloak-update 1\nversion=0.4.1\nsha256=\(digest)\noutcome=failed\nreason=app-swap\ntime=1800000000\n"
        let texts = [good, good.replacingOccurrences(of: "reason=app-swap", with: "reason=none"),
                     good.replacingOccurrences(of: "outcome=failed", with: "outcome=installed"),
                     good.replacingOccurrences(of: "version=0.4.1", with: "version=0.4.01"),
                     good.replacingOccurrences(of: "version=0.4.1", with: "version=10000.4.1"),
                     good.replacingOccurrences(of: "version=0.4.1", with: "version=0.4.1-dev"),
                     good.replacingOccurrences(of: "time=1800000000", with: "time=01"),
                     good.replacingOccurrences(of: "time=1800000000", with: "time=999999999999"),
                     good.replacingOccurrences(of: "time=1800000000", with: "time=1000000000000"),
                     good.replacingOccurrences(of: "reason=app-swap", with: "reason=a" + String(repeating: "-", count: 39)),
                     good.replacingOccurrences(of: "reason=app-swap", with: "reason=nonex"),
                     good + "\n", String(good.dropLast()), good.replacingOccurrences(of: "\n", with: "\r\n")]
        for text in texts {
            let data = Data(text.utf8)
            XCTAssertEqual(UpdateResult.parse(data) != nil, try matchesInFull(data), text)
        }
    }

    // MARK: Provenance, from the verifier's answer

    private func provenance(_ name: String) -> SigstoreProvenance {
        SigstoreProvenance(subjectName: name, commit: String(repeating: "a", count: 40), integratedTime: 1_800_000_000, repositoryID: "1")
    }

    func testAnArchiveIsProvenOnlyUnderTheNameItWasHandedOverAs() {
        let zip = "ZoneCloak-0.4.1-macos15.zip"
        XCTAssertEqual(UpdateProvenance.from(.success(provenance(zip)), expectedZipName: zip), .proven(subjectName: zip))
        // Another release's attestation, or another build of the same release, or a name that is
        // only alike: refused.
        for other in ["ZoneCloak-0.4.0-macos15.zip", "ZoneCloak-0.4.1-macos26.zip", "dist/\(zip)", "\(zip) ", "zonecloak-0.4.1-macos15.zip", ""] {
            XCTAssertEqual(UpdateProvenance.from(.success(provenance(other)), expectedZipName: zip), .refused, other)
        }
        XCTAssertEqual(UpdateProvenance.from(.success(provenance("")), expectedZipName: ""), .refused, "no name expected is no proof")
        for refusal in SigstoreRefusal.allCases {
            XCTAssertEqual(UpdateProvenance.from(.failure(refusal), expectedZipName: zip), .refused, refusal.rawValue)
        }
    }

    func testVerifyUpdateHoldsTheAttestationToTheArchivesOwnName() {
        let zip = "ZoneCloak-0.4.1-macos15.zip"
        XCTAssertTrue(UpdateMaintenance.verifyUpdate(zipPath: "/tmp/dist/\(zip)", verified: .success(provenance(zip))))
        XCTAssertTrue(UpdateMaintenance.verifyUpdate(zipPath: zip, verified: .success(provenance(zip))))
        // The same release's other build passed the version-only rule; it does not pass this one.
        XCTAssertFalse(UpdateMaintenance.verifyUpdate(zipPath: "/tmp/dist/\(zip)", verified: .success(provenance("ZoneCloak-0.4.1-macos26.zip"))))
        XCTAssertFalse(UpdateMaintenance.verifyUpdate(zipPath: "/tmp/dist/\(zip)", verified: .failure(.bundleMalformed)))
        // Not a release's name: refused even when proven.
        let dev = "ZoneCloak-0.4.1-dev-macos15.zip"
        XCTAssertFalse(UpdateMaintenance.verifyUpdate(zipPath: dev, verified: .success(provenance(dev))))
    }

    // MARK: Kept between runs

    func testAFailureThatWasNotRolledBackIsKeptAsSuch() throws {
        for kind in [UpdateFailureKind.swap(.appManagement), .swapNotBack(.helperNotStarted), .swapNotBack(.timedOut)] {
            let data = try JSONEncoder().encode(kind)
            XCTAssertEqual(try JSONDecoder().decode(UpdateFailureKind.self, from: data), kind)
            XCTAssertTrue(kind.provenSwapFailure)
        }
        XCTAssertThrowsError(try JSONDecoder().decode(UpdateFailureKind.self, from: Data(#"{"kind":"swapNotBack","word":"x"}"#.utf8)))
    }
}
