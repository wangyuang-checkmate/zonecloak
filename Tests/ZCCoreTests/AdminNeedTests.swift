import XCTest
@testable import ZCCore

/// Which administrative requests go without an administrator (0.4.0), and the two guards of a
/// password-free change: recorded entries are kept as they are, and the decision and the commit
/// see the same record.
final class AdminNeedTests: XCTestCase {
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Europe/Berlin"])
    private let userHome = "/Users/alice"
    private let auth = HelperRequest.testAuthorization

    private func app(_ id: String, _ path: String? = nil, children: Bool = false) -> ProtectedApp {
        ProtectedApp(bundleID: id, bundlePath: path ?? "/Applications/\(id).app", includeForeignChildren: children)
    }

    /// An entry as the record holds it: with what the helper resolved when it was protected.
    private func recorded(_ id: String, _ path: String? = nil, children: Bool = false) -> ProtectedApp {
        var entry = app(id, path, children: children)
        entry.resolvedBundlePath = "/Applications/Real-\(id).app"
        entry.resolvedExecutable = "/Applications/Real-\(id).app/Contents/MacOS/main"
        return entry
    }

    private func resolvedNow(_ entry: ProtectedApp) -> ProtectedApp {
        var out = entry
        out.resolvedBundlePath = entry.bundlePath
        out.resolvedExecutable = entry.bundlePath + "/Contents/MacOS/now"
        return out
    }

    private func record(_ apps: [ProtectedApp], enabled: Bool = true) -> HelperRecord {
        var record = HelperRecord()
        record.protectedApps = apps
        record.enabled = enabled
        record.zoneGuardRewrites = [3, 4]
        return record
    }

    // MARK: - The table

    func testTheClassifyTable() {
        let a = recorded("org.example.a"), b = recorded("org.example.b", children: true)
        let two = record([a, b])
        let fixes: [FixID] = [.locationServicesOff, .cityKeysRemoved]
        let rows: [(AdminRequest, HelperRecord, [FixID], AdminNeed, UInt)] = [
            // The protected list.
            (.setProtected([]), record([]), [], .none, #line),
            (.setProtected([app("org.example.a")]), record([]), [], .none, #line),
            (.setProtected([app("org.example.a"), app("org.example.b", children: true)]), two, [], .none, #line),
            (.setProtected([app("org.example.b", children: true), app("org.example.a")]), two, [], .none, #line),
            (.setProtected([app("org.example.a"), app("org.example.b", children: true), app("org.example.c")]), two, [], .none, #line),
            (.setProtected([app("org.example.c"), app("org.example.a"), app("org.example.d"), app("org.example.b", children: true)]),
             two, [], .none, #line),
            // An option that goes on freezes more; one that goes off freezes less.
            (.setProtected([app("org.example.a", children: true), app("org.example.b", children: true)]), two, [], .none, #line),
            (.setProtected([app("org.example.a"), app("org.example.b")]), two, [], .administrator, #line),
            (.setProtected([app("org.example.a"), app("org.example.b"), app("org.example.c")]), two, [], .administrator, #line),
            // Removed.
            (.setProtected([]), two, [], .administrator, #line),
            (.setProtected([app("org.example.a")]), two, [], .administrator, #line),
            (.setProtected([app("org.example.a"), app("org.example.c")]), two, [], .administrator, #line),
            // Replaced: another path under the same identifier, another identifier at the same
            // path, another spelling of the identifier.
            (.setProtected([app("org.example.a", "/Applications/Other.app"), app("org.example.b", children: true)]), two, [],
             .administrator, #line),
            (.setProtected([app("org.example.z", "/Applications/org.example.a.app"), app("org.example.b", children: true)]), two, [],
             .administrator, #line),
            (.setProtected([app("ORG.example.a"), app("org.example.b", children: true)]), two, [], .administrator, #line),
            // A new entry under an identifier or a path that stays is no addition.
            (.setProtected([app("org.example.a"), app("org.example.b", children: true), app("org.example.A", "/Applications/Copy.app")]),
             two, [], .administrator, #line),
            (.setProtected([app("org.example.a"), app("org.example.b", children: true), app("org.example.c", "/Applications/org.example.a.app")]),
             two, [], .administrator, #line),
            // The switch.
            (.setEnabled(true), record([a], enabled: false), [], .none, #line),
            (.setEnabled(true), record([a], enabled: true), [], .none, #line),
            (.setEnabled(false), record([a], enabled: true), [], .administrator, #line),
            (.setEnabled(false), record([a], enabled: false), [], .administrator, #line),
            // The zone by hand, clearing it included, and the restore.
            (.manualZone("Asia/Tokyo"), two, [], .administrator, #line),
            (.manualZone(nil), two, [], .administrator, #line),
            (.restoreAll, two, [], .administrator, #line),
            (.restoreAll, record([]), [], .administrator, #line),
            // The fixes: the chosen set again is a retry; one more, one fewer, another or one
            // named twice is not.
            (.applyFixes(fixes), two, fixes, .none, #line),
            (.applyFixes(fixes.reversed()), two, fixes, .none, #line),
            (.applyFixes([]), two, [], .none, #line),
            (.applyFixes(fixes + [.genericComputerName]), two, fixes, .administrator, #line),
            (.applyFixes([.locationServicesOff]), two, fixes, .administrator, #line),
            (.applyFixes([]), two, fixes, .administrator, #line),
            (.applyFixes([.locationServicesOff]), two, [], .administrator, #line),
            (.applyFixes([.locationServicesOff, .genericComputerName]), two, fixes, .administrator, #line),
            (.applyFixes([.locationServicesOff, .locationServicesOff, .cityKeysRemoved]), two, fixes, .administrator, #line),
        ]
        for (request, record, wanted, need, line) in rows {
            XCTAssertEqual(HelperPolicy.classify(request, record: record, wantedFixes: wanted), need, "\(request)", line: line)
            // A request that can never go free is never classified free.
            if !request.canBeFree { XCTAssertEqual(need, .administrator, line: line) }
        }
    }

    func testWhatCanEverBeFree() {
        let free: [AdminRequest] = [.setProtected([]), .setEnabled(true), .applyFixes([])]
        let never: [AdminRequest] = [.setEnabled(false), .manualZone(nil), .manualZone("Asia/Tokyo"), .restoreAll]
        for request in free { XCTAssertTrue(request.canBeFree, "\(request)") }
        for request in never { XCTAssertFalse(request.canBeFree, "\(request)") }
    }

    // MARK: - Admission

    func testAdmission() {
        let a = recorded("org.example.a")
        let state = record([a])
        func admit(_ request: AdminRequest, _ authorization: AdminAuthorization, wanted: [FixID] = []) -> AdminAdmission {
            HelperPolicy.admit(request, authorization: authorization, record: state, wantedFixes: wanted)
        }
        // Free: with or without an authorisation, authd is not asked.
        for authorization in [AdminAuthorization.absent, auth] {
            guard case .free(let ticket) = admit(.setProtected([app("org.example.a"), app("org.example.c")]), authorization) else {
                return XCTFail("an addition is free")
            }
            XCTAssertEqual(ticket.need, .none)
            XCTAssertEqual(ticket.merge?.kept, [a])
            XCTAssertEqual(ticket.merge?.added, [app("org.example.c")])
        }
        // An administrator's: authd with an authorisation, "needs one" without.
        guard case .askAuthd(let ticket) = admit(.setProtected([]), auth) else { return XCTFail("a removal asks authd") }
        XCTAssertEqual(ticket.need, .administrator)
        XCTAssertNil(ticket.merge)
        XCTAssertEqual(admit(.setProtected([]), .absent), .needsAuthorization)
        XCTAssertEqual(admit(.applyFixes([.cityKeysRemoved]), .absent), .needsAuthorization)
        XCTAssertEqual(admit(.setEnabled(false), .absent), .needsAuthorization)
        XCTAssertEqual(admit(.manualZone(nil), .absent), .needsAuthorization)
        XCTAssertEqual(admit(.restoreAll, AdminAuthorization(externalForm: Data(count: 5))), .needsAuthorization)
    }

    // MARK: - Guard 1: recorded entries are kept as they are

    func testAMergeKeepsRecordedEntriesByteForByte() throws {
        let a = recorded("org.example.a", children: true), b = recorded("org.example.b")
        // The request never carries resolved paths (`AdminRequest.validate`); a made-up one that
        // does changes nothing of what is kept.
        var forged = app("org.example.b")
        forged.resolvedBundlePath = "/Applications/Evil.app"
        forged.resolvedExecutable = "/Applications/Evil.app/Contents/MacOS/evil"
        let merge = HelperPolicy.mergeProtected(recorded: [a, b], requested: [app("org.example.c"), forged, app("org.example.a", children: true)])
        XCTAssertTrue(merge.addsOnly)
        XCTAssertEqual(merge.kept, [a, b], "in the record's order, with what the helper resolved then")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        XCTAssertEqual(try encoder.encode(merge.kept), try encoder.encode([a, b]))
        XCTAssertEqual(merge.added, [app("org.example.c")])
        XCTAssertNil(merge.added[0].resolvedBundlePath)

        // The one thing a kept entry takes from the request: its option going on.
        let on = HelperPolicy.mergeProtected(recorded: [a, b], requested: [app("org.example.a", children: true), app("org.example.b", children: true)])
        var bOn = b
        bOn.includeForeignChildren = true
        XCTAssertEqual(on.kept, [a, bOn])
        XCTAssertEqual(on.kept[1].resolvedExecutable, b.resolvedExecutable)
    }

    func testAMergeNamesWhatWouldBeLost() {
        let a = recorded("org.example.a", children: true), b = recorded("org.example.b")
        func weak(_ requested: [ProtectedApp]) -> [ProtectedMerge.Weakening] {
            HelperPolicy.mergeProtected(recorded: [a, b], requested: requested).weakenings
        }
        XCTAssertEqual(weak([app("org.example.a", children: true)]), [.removed])
        XCTAssertEqual(weak([app("org.example.a"), app("org.example.b")]), [.relaxed])
        XCTAssertEqual(weak([app("org.example.a", "/Applications/Moved.app", children: true), app("org.example.b")]), [.replaced])
        XCTAssertEqual(weak([app("org.example.a")]), [.removed, .relaxed])
        XCTAssertEqual(weak([]), [.removed])
    }

    func testAFreeAddResolvesOnlyTheNewEntriesAndCommitsTheOldOnesUntouched() {
        let a = recorded("org.example.a"), b = recorded("org.example.b", children: true)
        var state = record([a, b])
        let request = AdminRequest.setProtected([app("org.example.c"), app("org.example.a"), app("org.example.b", children: true), app("org.example.d")])
        guard case .free(let ticket) = HelperPolicy.admit(request, authorization: .absent, record: state, wantedFixes: []) else {
            return XCTFail("free")
        }
        var asked: [BundleID] = []
        let resolved = ProtectedAppResolution.resolveAdded(ticket) { entry in
            asked.append(entry.bundleID)
            return .success(self.resolvedNow(entry))
        }
        XCTAssertEqual(asked, ["org.example.c", "org.example.d"], "a recorded entry is never resolved again")
        guard case .success(let added) = resolved else { return XCTFail("resolved") }
        XCTAssertEqual(HelperPolicy.commit(ticket, resolvedAdded: added, record: &state, wantedFixes: []), .committed(changed: true))
        XCTAssertEqual(Array(state.protectedApps.prefix(2)), [a, b], "what was frozen by before is frozen by now")
        XCTAssertEqual(Array(state.protectedApps.suffix(2)), [resolvedNow(app("org.example.c")), resolvedNow(app("org.example.d"))])
        // Not an administrator's word: the zone guard's count stays.
        XCTAssertEqual(state.zoneGuardRewrites, [3, 4])
    }

    func testOneNewAppThatCannotBeProtectedRefusesTheWholeAdd() {
        var state = record([recorded("org.example.a")])
        let before = state
        let request = AdminRequest.setProtected([app("org.example.a"), app("org.example.c"), app("org.example.d")])
        guard case .free(let ticket) = HelperPolicy.admit(request, authorization: .absent, record: state, wantedFixes: []) else {
            return XCTFail("free")
        }
        let resolved = ProtectedAppResolution.resolveAdded(ticket) { entry in
            entry.bundleID == "org.example.d" ? .failure(.identifier) : .success(self.resolvedNow(entry))
        }
        XCTAssertEqual(resolved, .failure(.identifier))
        // And a commit with anything but exactly the ticket's new entries, resolved, changes nothing.
        let c = resolvedNow(app("org.example.c")), d = resolvedNow(app("org.example.d"))
        var relaxed = d
        relaxed.includeForeignChildren = true
        for wrong in [[], [c], [d, c], [c, app("org.example.d")], [c, resolvedNow(app("org.example.e"))], [c, relaxed], [c, d, d],
                      [c, resolvedNow(app("org.example.d", "/Applications/Elsewhere.app"))]] {
            XCTAssertEqual(HelperPolicy.commit(ticket, resolvedAdded: wrong, record: &state, wantedFixes: []), .refused)
            XCTAssertEqual(state, before)
        }
        XCTAssertEqual(HelperPolicy.commit(ticket, resolvedAdded: [c, d], record: &state, wantedFixes: []), .committed(changed: true))
    }

    func testResolveAddedRefusesATicketThatIsNotAFreeAdd() {
        let state = record([recorded("org.example.a")])
        guard case .askAuthd(let removal) = HelperPolicy.admit(.setProtected([]), authorization: auth, record: state, wantedFixes: []),
              case .free(let enable) = HelperPolicy.admit(.setEnabled(true), authorization: .absent, record: state, wantedFixes: []) else {
            return XCTFail("admission")
        }
        for ticket in [removal, enable] {
            XCTAssertEqual(ProtectedAppResolution.resolveAdded(ticket) { _ in XCTFail("nothing to resolve"); return .failure(.unreadable) },
                           .failure(.notProtectable))
        }
    }

    // MARK: - Guard 2: the decision and the commit see the same record

    func testTwoInterleavedAddsDoNotDropOne() {
        let a = recorded("org.example.a")
        var state = record([a])
        // Both built from the same list, as the window builds them.
        let first = AdminRequest.setProtected([app("org.example.a"), app("org.example.b")])
        let second = AdminRequest.setProtected([app("org.example.a"), app("org.example.c")])
        guard case .free(let one) = HelperPolicy.admit(first, authorization: .absent, record: state, wantedFixes: []),
              case .free(let two) = HelperPolicy.admit(second, authorization: .absent, record: state, wantedFixes: []) else {
            return XCTFail("both are additions to the record they read")
        }
        let b = resolvedNow(app("org.example.b")), c = resolvedNow(app("org.example.c"))
        XCTAssertEqual(HelperPolicy.commit(one, resolvedAdded: [b], record: &state, wantedFixes: []), .committed(changed: true))
        // The second was decided on a record that is gone: nothing changes.
        XCTAssertFalse(HelperPolicy.holds(two, record: state, wantedFixes: []))
        XCTAssertEqual(HelperPolicy.commit(two, resolvedAdded: [c], record: &state, wantedFixes: []), .stale)
        XCTAssertEqual(state.protectedApps, [a, b], "what the first added is still there")
        // Admitted again, against the record as it is now, it is a removal: an administrator's.
        XCTAssertEqual(HelperPolicy.admit(second, authorization: .absent, record: state, wantedFixes: []), .needsAuthorization)
    }

    func testATicketGoesStaleWithAnythingItWasDecidedOn() {
        let a = recorded("org.example.a")
        let request = AdminRequest.setProtected([app("org.example.a"), app("org.example.b")])
        let b = resolvedNow(app("org.example.b"))
        var changes: [(String, (inout HelperRecord) -> Void)] = [
            ("removed", { $0.protectedApps = [] }),
            ("option", { $0.protectedApps[0].includeForeignChildren = true }),
            ("resolved bundle", { $0.protectedApps[0].resolvedBundlePath = "/Applications/Swapped.app" }),
            ("resolved executable", { $0.protectedApps[0].resolvedExecutable = nil }),
            ("path", { $0.protectedApps[0].bundlePath = "/Applications/Other.app" }),
            ("another added", { $0.protectedApps.append(self.recorded("org.example.z")) }),
        ]
        // Field boundaries are part of the digest: two entries are not one with a longer name.
        changes.append(("split", { $0.protectedApps = [self.recorded("org.example"), self.recorded(".a")] }))
        for (name, change) in changes {
            var state = record([a])
            guard case .free(let ticket) = HelperPolicy.admit(request, authorization: .absent, record: state, wantedFixes: []) else {
                return XCTFail("free")
            }
            change(&state)
            let before = state
            XCTAssertEqual(HelperPolicy.commit(ticket, resolvedAdded: [b], record: &state, wantedFixes: []), .stale, name)
            XCTAssertEqual(state, before, name)
        }
        // The fixes chosen are part of what a retry was decided on.
        var state = record([a])
        guard case .free(let retry) = HelperPolicy.admit(.applyFixes([.cityKeysRemoved]), authorization: .absent, record: state,
                                                         wantedFixes: [.cityKeysRemoved]) else { return XCTFail("a retry is free") }
        XCTAssertEqual(HelperPolicy.commit(retry, record: &state, wantedFixes: [.cityKeysRemoved, .locationServicesOff]), .stale)
        XCTAssertEqual(HelperPolicy.commit(retry, record: &state, wantedFixes: []), .stale)
        XCTAssertEqual(HelperPolicy.commit(retry, record: &state, wantedFixes: [.cityKeysRemoved]), .committed(changed: false))
        // What a free request does not read does not stale it: the zone, the switch.
        guard case .free(let add) = HelperPolicy.admit(request, authorization: .absent, record: state, wantedFixes: []) else { return XCTFail("free") }
        state.acceptedZone = "Asia/Tokyo"
        state.enabled = false
        XCTAssertEqual(HelperPolicy.commit(add, resolvedAdded: [b], record: &state, wantedFixes: []), .committed(changed: true))
        XCTAssertFalse(state.enabled, "an addition does not switch protection")
    }

    func testCommitCarriesOutOnlyWhatNeedsNoAdministrator() {
        var state = record([recorded("org.example.a")], enabled: false)
        let before = state
        for request in [AdminRequest.setProtected([]), .setEnabled(false), .manualZone(nil), .manualZone("Asia/Tokyo"), .restoreAll,
                        .applyFixes([.cityKeysRemoved])] {
            guard case .askAuthd(let ticket) = HelperPolicy.admit(request, authorization: auth, record: state, wantedFixes: []) else {
                return XCTFail("\(request)")
            }
            XCTAssertEqual(HelperPolicy.commit(ticket, record: &state, wantedFixes: []), .refused, "\(request)")
            XCTAssertEqual(state, before)
        }
        guard case .free(let enable) = HelperPolicy.admit(.setEnabled(true), authorization: .absent, record: state, wantedFixes: []) else {
            return XCTFail("free")
        }
        XCTAssertEqual(HelperPolicy.commit(enable, record: &state, wantedFixes: []), .committed(changed: true))
        XCTAssertTrue(state.enabled)
        XCTAssertEqual(state.zoneGuardRewrites, [3, 4])
        XCTAssertEqual(HelperPolicy.commit(enable, record: &state, wantedFixes: []), .committed(changed: false))
    }

    func testAFullListTakesNoMore() {
        let full = (0..<HelperChannel.maxProtectedApps).map { recorded("org.example.n\($0)") }
        let state = record(full)
        let request = AdminRequest.setProtected(full.map { app($0.bundleID) } + [app("org.example.more")])
        guard case .free(let ticket) = HelperPolicy.admit(request, authorization: .absent, record: state, wantedFixes: []) else {
            return XCTFail("classified on the entries alone; the count is the commit's")
        }
        XCTAssertEqual(ProtectedAppResolution.resolveAdded(ticket) { .success(self.resolvedNow($0)) }, .failure(.notProtectable))
        var changed = state
        XCTAssertEqual(HelperPolicy.commit(ticket, resolvedAdded: [resolvedNow(app("org.example.more"))], record: &changed, wantedFixes: []),
                       .refused)
        XCTAssertEqual(changed, state)
    }

    func testOneAdministrativeRequestAtATime() {
        var serial = AdminSerial()
        XCTAssertTrue(serial.begin())
        XCTAssertFalse(serial.begin(), "a second while the first is not committed is refused")
        XCTAssertTrue(serial.busy)
        serial.end()
        XCTAssertTrue(serial.begin())
    }

    // MARK: - The wire

    func testAnAddOnlyRequestTravelsWithoutAnAuthorisation() throws {
        let free: [AdminRequest] = [.setProtected([app("org.mozilla.firefox", "/Applications/Firefox.app")]), .setEnabled(true),
                                    .applyFixes([.cityKeysRemoved])]
        for admin in free {
            let request = HelperRequest.admin(admin, authorization: .absent)
            let data = try HelperChannel.encode(request)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertNil(object["authorization"], "\(admin)")
            let read = try HelperChannel.decodeRequest(data, catalog: catalog, userHome: userHome)
            XCTAssertEqual(read, request)
            guard case .admin(_, let authorization) = read else { return XCTFail("an administrative request") }
            XCTAssertTrue(authorization.isAbsent)
            XCTAssertTrue(read.needsAdmin, "still one of the requests that change protection")
        }
        // Its fields are checked all the same.
        XCTAssertThrowsError(try HelperChannel.decodeRequest(Data(#"{"request":"setProtected","apps":[{"bundleID":"com.apple.finder","bundlePath":"/System/Library/CoreServices/Finder.app"}]}"#.utf8),
                                                             catalog: catalog, userHome: userHome)) { error in
            XCTAssertNotEqual(error as? HelperMessageError, .authorization)
        }
    }

    func testWhatCanNeverBeFreeIsStoppedWithoutAnAuthorisationBeforeItsFieldsAreRead() throws {
        for text in [#"{"request":"setEnabled","enabled":false}"#, #"{"request":"restoreAll"}"#, #"{"request":"manualZone","zone":null}"#,
                     #"{"request":"manualZone","zone":"Asia/Atlantis"}"#] {
            XCTAssertThrowsError(try HelperChannel.decodeRequest(Data(text.utf8), catalog: catalog, userHome: userHome), text) { error in
                XCTAssertEqual(error as? HelperMessageError, .authorization, text)
                XCTAssertEqual((error as? HelperMessageError)?.reply, .needsAdmin)
            }
        }
        // An authorisation of the wrong form is none, for a request that could go free as well:
        // only "absent" is the form of a request that asks for nothing.
        for bytes in [1, 31, 33] {
            let request = HelperRequest.admin(.setEnabled(true), authorization: AdminAuthorization(externalForm: Data(count: bytes)))
            XCTAssertThrowsError(try request.validate(catalog: catalog, userHome: userHome)) { error in
                XCTAssertEqual(error as? HelperMessageError, .authorization, "\(bytes) bytes")
            }
        }
    }

    func testTheNeedsAuthorisationAnswerRoundTrips() throws {
        let data = try HelperChannel.encode(HelperReply.needsAdmin)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"{"reply":"needsAdmin"}"#)
        XCTAssertEqual(try HelperChannel.decodeReply(data), .needsAdmin)
        XCTAssertEqual(AdminAdmission.needsAuthorization.reply, .needsAdmin)
        let state = record([])
        guard case .free(let ticket) = HelperPolicy.admit(.setEnabled(true), authorization: .absent, record: state, wantedFixes: []) else {
            return XCTFail("free")
        }
        XCTAssertNil(AdminAdmission.free(ticket).reply, "answered once it is carried out")
        XCTAssertNil(AdminAdmission.askAuthd(ticket).reply)
    }

    // MARK: - The agent's side

    func testTheAgentAsksForAPasswordOnlyWhenTheHelperSaysSo() {
        // Sent bare first where it can go free; with an authorisation from the start otherwise.
        XCTAssertEqual(AdminSend.first(for: .setEnabled(true)), .bare)
        XCTAssertEqual(AdminSend.first(for: .setProtected([])), .bare)
        XCTAssertEqual(AdminSend.first(for: .applyFixes([])), .bare)
        XCTAssertEqual(AdminSend.first(for: .setEnabled(false)), .authorized)
        XCTAssertEqual(AdminSend.first(for: .manualZone(nil)), .authorized)
        XCTAssertEqual(AdminSend.first(for: .restoreAll), .authorized)
        // "Needs an administrator" to a bare request: once more, with one. Anything else is the answer.
        XCTAssertEqual(AdminSend.next(after: .needsAdmin, to: .bare), .authorized)
        XCTAssertNil(AdminSend.next(after: .needsAdmin, to: .authorized), "the dialog was cancelled: not asked again")
        for reply in [HelperReply.accepted, .refused, nil] {
            XCTAssertNil(AdminSend.next(after: reply, to: .bare))
            XCTAssertNil(AdminSend.next(after: reply, to: .authorized))
        }
    }

    func testNothingOfATicketIsPrinted() {
        let state = record([recorded("org.example.a")])
        guard case .free(let ticket) = HelperPolicy.admit(.setProtected([app("org.example.a"), app("org.example.b")]), authorization: .absent,
                                                          record: state, wantedFixes: []) else { return XCTFail("free") }
        for printed in [String(describing: ticket), String(reflecting: ticket), String(describing: ticket.merge), "\(AdminAdmission.free(ticket))"] {
            XCTAssertFalse(printed.contains("/Applications"), printed)
            XCTAssertFalse(printed.contains("org.example"), printed)
        }
    }
}

// MARK: - System DNS follows the VPN (0.4.4): opt-in, both ways an administrator's

extension AdminNeedTests {
    func testTurningTheFixOnNeedsAnAdministrator() {
        let request = AdminRequest.applyFixes(HelperFixes.defaultFixes + [.systemDNSFollowsVPN])
        XCTAssertEqual(HelperPolicy.classify(request, record: HelperRecord(), wantedFixes: HelperFixes.defaultFixes), .administrator)
    }

    func testTurningTheFixOffNeedsAnAdministrator() {
        let request = AdminRequest.applyFixes(HelperFixes.defaultFixes)
        XCTAssertEqual(HelperPolicy.classify(request, record: HelperRecord(), wantedFixes: HelperFixes.defaultFixes + [.systemDNSFollowsVPN]),
                       .administrator)
    }

    func testTheSameSetWithTheFixAgainNeedsNoAdministrator() throws {
        let wanted = HelperFixes.defaultFixes + [.systemDNSFollowsVPN]
        let request = AdminRequest.applyFixes(wanted.reversed())
        XCTAssertEqual(HelperPolicy.classify(request, record: HelperRecord(), wantedFixes: wanted), .none)
        // And the request is one the helper reads.
        let sent = HelperRequest.admin(request, authorization: HelperRequest.testAuthorization)
        XCTAssertEqual(try JSONDecoder().decode(HelperRequest.self, from: try JSONEncoder().encode(sent)), sent)
    }
}
