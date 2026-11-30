import XCTest
@testable import ZCCore

final class ManifestTests: XCTestCase {
    private let webrtc = OwnedTarget.preference(domain: "com.google.Chrome", key: "WebRtcIPHandling", subkey: nil)
    private let strict = PlistValue.string("disable_non_proxied_udp")
    private let tun = PlistValue.string("default_public_interface_only")

    /// A tiny outside world: applies the operations of a plan the way the platform layer would.
    private final class World {
        var values: [OwnedTarget: PlistValue] = [:]
        func apply(_ plan: ManifestPlan, to manifest: inout Manifest) {
            manifest.record(plan.record)          // journal first
            for op in plan.ops {
                switch op {
                case .write(let target, let value): values[target] = value
                case .restore(let target, let prior): values[target] = prior
                }
            }
            manifest.forget(plan.forget)
        }
    }

    func testFirstWriteIsJournalledWithAbsentPrior() {
        let world = World()
        var manifest = Manifest()
        let plan = manifest.plan(desired: [webrtc: strict], current: { world.values[$0] }, now: 10)
        XCTAssertEqual(plan.record, [ManifestEntry(target: webrtc, prior: nil, ours: strict, writtenAt: 10)])
        XCTAssertEqual(plan.ops, [.write(webrtc, strict)])
        XCTAssertTrue(plan.isClean)
        world.apply(plan, to: &manifest)
        XCTAssertEqual(world.values[webrtc], strict)
        XCTAssertEqual(manifest.entries.count, 1)
    }

    func testReplanIsIdempotent() {
        let world = World()
        var manifest = Manifest()
        world.apply(manifest.plan(desired: [webrtc: strict], current: { world.values[$0] }, now: 10), to: &manifest)
        let again = manifest.plan(desired: [webrtc: strict], current: { world.values[$0] }, now: 20)
        XCTAssertTrue(again.record.isEmpty)
        XCTAssertTrue(again.ops.isEmpty)
        XCTAssertTrue(again.isClean)
    }

    func testRestoreRemovesAKeyThatWasAbsentBefore() {
        let world = World()
        var manifest = Manifest()
        world.apply(manifest.plan(desired: [webrtc: strict], current: { world.values[$0] }, now: 10), to: &manifest)
        let restore = manifest.plan(desired: [:], current: { world.values[$0] }, now: 20)
        XCTAssertEqual(restore.ops, [.restore(webrtc, nil)])
        XCTAssertEqual(restore.forget, [webrtc])
        world.apply(restore, to: &manifest)
        XCTAssertNil(world.values[webrtc])
        XCTAssertTrue(manifest.entries.isEmpty)
    }

    func testAKeySomebodyElseHoldsIsNeverOverwritten() {
        let world = World()
        world.values[webrtc] = .string("default")
        let manifest = Manifest()
        let plan = manifest.plan(desired: [webrtc: strict], current: { world.values[$0] }, now: 10)
        XCTAssertTrue(plan.ops.isEmpty)
        XCTAssertTrue(plan.record.isEmpty)
        XCTAssertEqual(plan.foreign, [webrtc])
        XCTAssertFalse(plan.isClean)
    }

    func testAValueAlreadyAsWantedIsNotClaimed() {
        let world = World()
        world.values[webrtc] = strict           // an administrator set the same value
        var manifest = Manifest()
        let plan = manifest.plan(desired: [webrtc: strict], current: { world.values[$0] }, now: 10)
        XCTAssertTrue(plan.ops.isEmpty && plan.record.isEmpty && plan.isClean)
        world.apply(plan, to: &manifest)
        // Restoring later must not remove what was never ours.
        let restore = manifest.plan(desired: [:], current: { world.values[$0] }, now: 20)
        XCTAssertTrue(restore.ops.isEmpty)
        XCTAssertEqual(world.values[webrtc], strict)
    }

    func testThreeWayRevertLeavesAChangedValueAndReportsIt() {
        let world = World()
        var manifest = Manifest()
        world.apply(manifest.plan(desired: [webrtc: strict], current: { world.values[$0] }, now: 10), to: &manifest)
        world.values[webrtc] = .string("default")      // somebody changed our key
        let restore = manifest.plan(desired: [:], current: { world.values[$0] }, now: 20)
        XCTAssertTrue(restore.ops.isEmpty)
        XCTAssertTrue(restore.forget.isEmpty)
        XCTAssertEqual(restore.conflicts, [ManifestConflict(target: webrtc, ours: strict, found: .string("default"))])
        world.apply(restore, to: &manifest)
        XCTAssertEqual(world.values[webrtc], .string("default"))
        XCTAssertEqual(manifest.entries.count, 1, "the entry stays so that the conflict remains visible")
    }

    func testAValueAlreadyBackToPriorIsJustForgotten() {
        let world = World()
        var manifest = Manifest()
        world.apply(manifest.plan(desired: [webrtc: strict], current: { world.values[$0] }, now: 10), to: &manifest)
        world.values[webrtc] = nil                      // the user deleted the key by hand
        let restore = manifest.plan(desired: [:], current: { world.values[$0] }, now: 20)
        XCTAssertTrue(restore.ops.isEmpty)
        XCTAssertEqual(restore.forget, [webrtc])
        XCTAssertTrue(restore.isClean)
    }

    func testChangingOurOwnValueKeepsTheOriginalPrior() {
        let world = World()
        var manifest = Manifest()
        world.apply(manifest.plan(desired: [webrtc: strict], current: { world.values[$0] }, now: 10), to: &manifest)
        let change = manifest.plan(desired: [webrtc: tun], current: { world.values[$0] }, now: 20)
        XCTAssertEqual(change.ops, [.write(webrtc, tun)])
        XCTAssertEqual(change.record, [ManifestEntry(target: webrtc, prior: nil, ours: tun, writtenAt: 20)])
        world.apply(change, to: &manifest)
        XCTAssertEqual(manifest.entries.count, 1)
        world.apply(manifest.plan(desired: [:], current: { world.values[$0] }, now: 30), to: &manifest)
        XCTAssertNil(world.values[webrtc])
    }

    func testChangingAValueSomebodyTouchedIsAConflict() {
        let world = World()
        var manifest = Manifest()
        world.apply(manifest.plan(desired: [webrtc: strict], current: { world.values[$0] }, now: 10), to: &manifest)
        world.values[webrtc] = .string("default")
        let change = manifest.plan(desired: [webrtc: tun], current: { world.values[$0] }, now: 20)
        XCTAssertTrue(change.ops.isEmpty)
        XCTAssertEqual(change.conflicts.count, 1)
    }

    func testAJournalledWriteThatNeverTookPlaceIsRepeated() {
        let world = World()
        var manifest = Manifest()
        // The entry reached the journal, then the write itself failed.
        manifest.record(manifest.plan(desired: [webrtc: strict], current: { world.values[$0] }, now: 10).record)
        XCTAssertNil(world.values[webrtc])
        let again = manifest.plan(desired: [webrtc: strict], current: { world.values[$0] }, now: 20)
        XCTAssertEqual(again.ops, [.write(webrtc, strict)], "the value is what it was before us: writing is safe")
        XCTAssertTrue(again.isClean)
        world.apply(again, to: &manifest)
        XCTAssertEqual(world.values[webrtc], strict)
        XCTAssertEqual(manifest.entry(for: webrtc)?.prior, nil)
    }

    func testDictionarySubKeysAreOwnedOneByOne() {
        let ours = OwnedTarget.preference(domain: "org.mozilla.firefox", key: "Preferences", subkey: "media.peerconnection.ice.no_host")
        let theirs = OwnedTarget.preference(domain: "org.mozilla.firefox", key: "Preferences", subkey: "browser.startup.homepage")
        let world = World()
        world.values[theirs] = .dict(["Value": .string("https://intranet.example/"), "Status": .string("locked")])
        var manifest = Manifest()
        let value = PlistValue.dict(["Value": .bool(true), "Status": .string("locked")])
        world.apply(manifest.plan(desired: [ours: value], current: { world.values[$0] }, now: 10), to: &manifest)
        XCTAssertEqual(world.values[ours], value)
        world.apply(manifest.plan(desired: [:], current: { world.values[$0] }, now: 20), to: &manifest)
        XCTAssertNil(world.values[ours])
        XCTAssertNotNil(world.values[theirs], "a sibling entry set by somebody else is never touched")
    }

    func testPriorValueIsPutBack() {
        let env = OwnedTarget.sessionEnv(name: "TZ")
        var manifest = Manifest()
        // Recorded by an earlier version of the tool that replaced an existing value on purpose.
        manifest.record([ManifestEntry(target: env, prior: .string("Europe/Paris"), ours: .string("Asia/Tokyo"), writtenAt: 1)])
        let world = World()
        world.values[env] = .string("Asia/Tokyo")
        world.apply(manifest.plan(desired: [:], current: { world.values[$0] }, now: 2), to: &manifest)
        XCTAssertEqual(world.values[env], .string("Europe/Paris"))
    }

    func testOperationsComeInAStableOrder() {
        let targets: [OwnedTarget: PlistValue] = [
            .preference(domain: "b", key: "k", subkey: nil): .int(1),
            .preference(domain: "a", key: "k", subkey: nil): .int(1),
            .sessionEnv(name: "TZ"): .string("Asia/Tokyo"),
            .loginItem: .bool(true),
        ]
        let plan = Manifest().plan(desired: targets, current: { _ in nil }, now: 1)
        XCTAssertEqual(plan.ops.map { op -> OwnedTarget in
            if case .write(let target, _) = op { return target }
            return .loginItem
        }, [.loginItem, .sessionEnv(name: "TZ"), .preference(domain: "a", key: "k", subkey: nil), .preference(domain: "b", key: "k", subkey: nil)])
    }

    func testManifestIsCodable() throws {
        var manifest = Manifest()
        manifest.record([
            ManifestEntry(target: webrtc, prior: nil, ours: strict, writtenAt: 1),
            ManifestEntry(target: .sessionEnv(name: "TZ"), prior: .string("x"), ours: .string("Asia/Tokyo"), writtenAt: 2),
            ManifestEntry(target: .loginItem, prior: .bool(false), ours: .bool(true), writtenAt: 3),
            ManifestEntry(target: .preference(domain: "org.mozilla.firefox", key: "Permissions", subkey: "Location"), prior: nil,
                          ours: .dict(["BlockNewRequests": .bool(true), "Locked": .bool(true), "n": .int(2), "d": .double(1.5), "a": .array([.string("x")])]),
                          writtenAt: 4),
        ])
        let data = try StateCoding.encode(manifest)
        XCTAssertEqual(try StateCoding.decode(Manifest.self, from: data), manifest)
    }

    /// scripts/uninstall.sh reads this file as text once the app is gone: with all white space
    /// taken out, the record of a preference reads "domain":"…","key":"…" and that of the login
    /// item "target":{"loginItem":{}}. Whoever changes the encoding changes `recorded` and
    /// `login_item_recorded` in that script with it.
    func testAPreferenceRecordHasTheTextFormTheUninstallerLooksFor() throws {
        var manifest = Manifest()
        manifest.record([
            ManifestEntry(target: webrtc, prior: nil, ours: strict, writtenAt: 1),
            ManifestEntry(target: .preference(domain: "org.mozilla.firefox", key: "Permissions", subkey: "Location"),
                          prior: nil, ours: .bool(true), writtenAt: 2),
            ManifestEntry(target: .loginItem, prior: nil, ours: .bool(true), writtenAt: 3),
        ])
        let text = String(decoding: try StateCoding.encode(manifest), as: UTF8.self).filter { !$0.isWhitespace }
        XCTAssertTrue(text.contains(#""domain":"com.google.Chrome","key":"WebRtcIPHandling""#), text)
        XCTAssertTrue(text.contains(#""domain":"org.mozilla.firefox","key":"Permissions","subkey":"Location""#), text)
        XCTAssertTrue(text.contains(#""target":{"loginItem":{}}"#), text)
    }

    /// The same for the two variables the self-check puts into the login session: the script
    /// removes one only when the record names it with the value the session has now
    /// (`session_variable_recorded`). The slash in the name of a zone may be written as it is or
    /// with a backslash before it, depending on the encoder; the script looks for both.
    func testASessionVariableRecordHasTheTextFormTheUninstallerLooksFor() throws {
        var manifest = Manifest()
        manifest.record([
            ManifestEntry(target: .sessionEnv(name: "TZ"), prior: nil, ours: .string("America/New_York"), writtenAt: 1),
            ManifestEntry(target: .sessionEnv(name: "__XPC_TZ"), prior: nil, ours: .string("America/New_York"), writtenAt: 1),
        ])
        let text = String(decoding: try StateCoding.encode(manifest), as: UTF8.self).filter { !$0.isWhitespace }
        for name in ["TZ", "__XPC_TZ"] {
            let plain = #""ours":{"string":{"_0":"America/New_York"}},"target":{"sessionEnv":{"name":""# + name + #""}}"#
            let escaped = #""ours":{"string":{"_0":"America\/New_York"}},"target":{"sessionEnv":{"name":""# + name + #""}}"#
            XCTAssertTrue(text.contains(plain) || text.contains(escaped), text)
        }
    }
}
