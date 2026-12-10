import Foundation

// Which administrative requests need an administrator (0.4.0), decided by the helper.
//
// Until 0.3.1 every `HelperRequest.admin` went to authd, whose right is never cached: one password
// dialog per change, one per app added. The principle now: a request that can only ADD protection
// needs no administrator; whatever weakens or rewrites protection keeps the dialog.
//
//   no administrator   the protected list with every recorded entry still on it as it is and only
//                      new ones added (an entry's "freeze what it starts" may go on, never off);
//                      protection switched on; the fixes already chosen asked for again (a retry)
//   an administrator   an app removed or replaced, an option relaxed, protection switched off, the
//                      zone set by hand or cleared (clearing undoes an administrator's choice and
//                      starts following again), a fix not chosen before (or one dropped), restore
//
// The helper decides, never the agent: `HelperPolicy.admit` is what the helper asks before it
// asks authd, and what it answers a request without an authorisation by ("needs an
// administrator"; the agent then asks and sends the request again with one).
//
// Two things a password-free change must not become, each kept here in pure code:
//
// - A way to swap what is frozen. The helper resolves a protected app (real path, executable)
//   once, when it is protected (`ProtectedAppResolution`). A password-free change resolves only the
//   NEW entries; every recorded one is kept exactly as the record holds it (`mergeProtected`,
//   `ProtectedAppResolution.resolveAdded`). Resolved again, an entry whose bundle was replaced on
//   disk since would have the freeze follow the replacement, with no administrator asked.
// - A way to drop an entry by a race. The window sends the whole list with every change. Two
//   "add only" requests built from the same list, carried out one after the other, would leave
//   the list of the second, without what the first added: a removal nobody authorised. So the
//   decision and the change see the same record: a decision is a ticket that holds a digest of
//   what it read, and `commit` changes the record only while that digest still holds; otherwise
//   nothing changes and the request is admitted again, against the record as it is now (where it
//   is a removal, and needs an administrator). The helper also takes one administrative request
//   at a time, from its arrival to its commit (`AdminSerial`).
//
// What a password-free change never touches: the zone guard's count (`zoneGuardRewrites`, which
// only an administrator's word starts afresh), the manual zone, following, the originals.

/// Whether an administrative request needs an administrator's authorisation.
public enum AdminNeed: String, CaseIterable, Sendable {
    /// It can only add protection: carried out for the agent the helper already checked (pinned
    /// code, the owner's user), with no dialog.
    case none
    /// It weakens or rewrites protection: authd decides, with its dialog.
    case administrator
}

extension AdminAuthorization {
    /// No authorisation: what a request carries that came without one.
    public static let absent = AdminAuthorization(externalForm: Data())

    /// None came with the request (missing on the wire).
    public var isAbsent: Bool { externalForm.isEmpty }
}

extension AdminRequest {
    /// Whether a request of this kind can ever go without an administrator. The others are
    /// refused without an authorisation before the record is looked at (`HelperRequest.validate`),
    /// and the agent sends them with one from the start.
    public var canBeFree: Bool {
        switch self {
        case .setProtected, .setEnabled(true), .applyFixes: return true
        case .setEnabled(false), .manualZone, .restoreAll, .forgetWiFiNetworks, .pauseTunnelGuard, .resetBrowserCountry: return false
        }
    }
}

/// A requested protected list set against the recorded one: what stays exactly as recorded, what
/// is new, and whether anything of the record would be lost.
public struct ProtectedMerge: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// How a requested list takes something away from the recorded one.
    public enum Weakening: String, CaseIterable, Sendable {
        /// A recorded app is not on the requested list.
        case removed
        /// A recorded app's identifier or path is on the requested list with the other one changed
        /// (another copy, another spelling), or a new entry collides with an entry that stays.
        case replaced
        /// A recorded app's "freeze the programs it starts" would go from on to off.
        case relaxed
    }

    /// The recorded entries that stay, each exactly as the record holds it (the paths the helper
    /// resolved included), in the record's order. One field may differ: `includeForeignChildren`
    /// that the request turns on.
    public let kept: [ProtectedApp]
    /// The entries the record does not hold, as requested, in the request's order, without
    /// resolved paths (whatever the request carried): these, and only these, the helper resolves.
    public let added: [ProtectedApp]
    /// What the requested list would take away, in the order of the cases; empty for an addition.
    public let weakenings: [Weakening]

    /// Every recorded entry stays as it is and nothing is relaxed: the list only grows.
    public var addsOnly: Bool { weakenings.isEmpty }

    public var description: String {
        "protected list: \(kept.count) kept, \(added.count) new"
            + (weakenings.isEmpty ? "" : ", " + weakenings.map(\.rawValue).joined(separator: ", "))
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// The helper's decision on one administrative request, with what it was decided on. Made by
/// `HelperPolicy.admit` only; `HelperPolicy.commit` carries a password-free one out, and only
/// while the record is still the one the decision read.
public struct AdminTicket: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    public let request: AdminRequest
    public let need: AdminNeed
    /// For a password-free change of the protected list: what is kept and what is new.
    public let merge: ProtectedMerge?
    /// A digest of what the decision read: the recorded protected list, entry by entry with
    /// everything the helper resolved, and the fixes chosen.
    let basis: String

    init(request: AdminRequest, need: AdminNeed, merge: ProtectedMerge?, basis: String) {
        self.request = request
        self.need = need
        self.merge = merge
        self.basis = basis
    }

    public var description: String { "\(request): " + (need == .none ? "no administrator needed" : "an administrator is needed") }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What the helper does with an administrative request as it arrived.
public enum AdminAdmission: Equatable, Sendable {
    /// It needs no administrator: authd is not asked, whether or not an authorisation came. The
    /// helper resolves the new apps (`ProtectedAppResolution.resolveAdded`) and commits
    /// (`HelperPolicy.commit`).
    case free(AdminTicket)
    /// It needs an administrator and came with an authorisation of the right form: authd decides
    /// (its dialog), and what it grants is carried out as it always was.
    case askAuthd(AdminTicket)
    /// It needs an administrator and came with no authorisation: answered with
    /// `HelperReply.needsAdmin`, and nothing is done. The agent asks and sends it again.
    case needsAuthorization
}

/// How committing a password-free request went.
public enum AdminCommit: Equatable, Sendable {
    /// The record holds what was asked. `changed` is false when it already did (the same list
    /// again, protection that was on), and for a retry of the fixes, which changes no record: the
    /// helper runs its fixes again.
    case committed(changed: Bool)
    /// The record (or the fixes chosen) is no longer what the ticket was decided on: nothing
    /// changed. The request is admitted again, against the record as it is now.
    case stale
    /// Not a ticket this carries out (it needs an administrator), or the resolved apps are not
    /// the ticket's new ones: nothing changed, and the request is refused.
    case refused
}

/// One administrative request at a time, from its arrival until its change is in the record (or
/// it was answered without one). A second that arrives meanwhile is refused; the window sends one
/// at a time anyway. authd's dialog, the resolving of new apps off the helper's main queue and the
/// commit all happen inside one turn, so that no other request reads a record the first is about
/// to change.
public struct AdminSerial: Equatable, Sendable {
    public private(set) var busy = false

    public init() {}

    /// Takes the turn. `false` while another request has it: answer `HelperReply.refused`.
    public mutating func begin() -> Bool {
        guard !busy else { return false }
        busy = true
        return true
    }

    /// Gives the turn back, once the reply to the request is on its way.
    public mutating func end() {
        busy = false
    }
}

extension HelperPolicy {
    /// Whether a request needs an administrator, given the record and the fixes chosen
    /// (`HelperFixState.wanted`). Pure, and the only place that decides it.
    public static func classify(_ request: AdminRequest, record: HelperRecord, wantedFixes: [FixID]) -> AdminNeed {
        switch request {
        case .setProtected(let apps):
            return mergeProtected(recorded: record.protectedApps, requested: apps).addsOnly ? .none : .administrator
        case .setEnabled(let on):
            return on ? .none : .administrator
        case .applyFixes(let fixes):
            // The same set again is a retry. One fix more changes what this Mac is made to show,
            // one fewer takes a fix back: both are an administrator's.
            return fixes.count == Set(fixes).count && Set(fixes) == Set(wantedFixes) ? .none : .administrator
        case .manualZone, .restoreAll, .forgetWiFiNetworks, .pauseTunnelGuard, .resetBrowserCountry:
            return .administrator
        }
    }

    /// Sets a requested list against the recorded one. A recorded entry stays only when the request
    /// names it by the same identifier and the same path, byte for byte; then it is kept as the
    /// record holds it, and nothing the request says about it is taken but "freeze what it starts"
    /// going on. Anything else that touches a recorded entry is a weakening.
    public static func mergeProtected(recorded: [ProtectedApp], requested: [ProtectedApp]) -> ProtectedMerge {
        var weakenings: Set<ProtectedMerge.Weakening> = []
        var kept: [ProtectedApp] = []
        var taken: Set<Int> = []
        for entry in recorded {
            if let index = requested.firstIndex(where: { $0.bundleID == entry.bundleID && $0.bundlePath == entry.bundlePath }) {
                taken.insert(index)
                var same = entry
                if entry.includeForeignChildren && !requested[index].includeForeignChildren { weakenings.insert(.relaxed) }
                same.includeForeignChildren = entry.includeForeignChildren || requested[index].includeForeignChildren
                kept.append(same)
            } else if requested.contains(where: { $0.bundleID.lowercased() == entry.bundleID.lowercased() || $0.bundlePath == entry.bundlePath }) {
                weakenings.insert(.replaced)
            } else {
                weakenings.insert(.removed)
            }
        }
        var added: [ProtectedApp] = []
        var identifiers = Set(kept.map { $0.bundleID.lowercased() })
        var paths = Set(kept.map(\.bundlePath))
        for (index, app) in requested.enumerated() where !taken.contains(index) {
            // A new entry under an identifier or a path that is on the list already is no
            // addition: the list holds one entry per app.
            if !identifiers.insert(app.bundleID.lowercased()).inserted || !paths.insert(app.bundlePath).inserted {
                weakenings.insert(.replaced)
            }
            added.append(ProtectedApp(bundleID: app.bundleID, bundlePath: app.bundlePath, includeForeignChildren: app.includeForeignChildren))
        }
        return ProtectedMerge(kept: kept, added: added, weakenings: ProtectedMerge.Weakening.allCases.filter(weakenings.contains))
    }

    /// The digest a ticket keeps of what it was decided on.
    static func adminBasis(record: HelperRecord, wantedFixes: [FixID]) -> String {
        var bytes: [UInt8] = []
        func put(_ text: String?) {
            guard let text = text else {
                bytes.append(0)
                return
            }
            bytes.append(1)
            let utf8 = Array(text.utf8)
            var count = UInt64(utf8.count).bigEndian
            withUnsafeBytes(of: &count) { bytes.append(contentsOf: $0) }
            bytes.append(contentsOf: utf8)
        }
        put("protected")
        put(String(record.protectedApps.count))
        for app in record.protectedApps {
            put(app.bundleID)
            put(app.bundlePath)
            put(app.includeForeignChildren ? "1" : "0")
            put(app.resolvedBundlePath)
            put(app.resolvedExecutable)
        }
        put("fixes")
        for fix in Set(wantedFixes).map(\.rawValue).sorted() { put(fix) }
        return SHA256.hex(bytes)
    }

    static func ticket(for request: AdminRequest, record: HelperRecord, wantedFixes: [FixID]) -> AdminTicket {
        let need = classify(request, record: record, wantedFixes: wantedFixes)
        var merge: ProtectedMerge?
        if need == .none, case .setProtected(let apps) = request { merge = mergeProtected(recorded: record.protectedApps, requested: apps) }
        return AdminTicket(request: request, need: need, merge: merge, basis: adminBasis(record: record, wantedFixes: wantedFixes))
    }

    /// What the helper does with an administrative request as it arrived (decoded and validated
    /// already), before it asks authd anything.
    /// - Parameters:
    ///   - authorization: as it came with the request; `AdminAuthorization.absent` when none did.
    ///   - wantedFixes: the fixes chosen (`HelperFixState.wanted`).
    public static func admit(_ request: AdminRequest, authorization: AdminAuthorization, record: HelperRecord,
                             wantedFixes: [FixID]) -> AdminAdmission {
        let made = ticket(for: request, record: record, wantedFixes: wantedFixes)
        switch made.need {
        case .none: return .free(made)
        case .administrator: return authorization.isWellFormed ? .askAuthd(made) : .needsAuthorization
        }
    }

    /// Whether the record is still the one the ticket was decided on.
    public static func holds(_ ticket: AdminTicket, record: HelperRecord, wantedFixes: [FixID]) -> Bool {
        ticket.basis == adminBasis(record: record, wantedFixes: wantedFixes)
    }

    /// Puts a password-free request into the record: the only way one gets there. Nothing changes
    /// unless the ticket needs no administrator and the record is still the one it was decided on.
    ///
    /// - The protected list becomes the recorded entries as they are (`ProtectedMerge.kept`)
    ///   followed by `resolvedAdded`: the ticket's new entries, each with the paths the helper
    ///   resolved for it just now (`ProtectedAppResolution.resolveAdded`), in the ticket's order.
    /// - Protection goes on.
    /// - A retry of the fixes changes nothing here: the helper runs the chosen fixes again.
    ///
    /// Left as they are: the zone guard's count, the manual zone, following, the originals.
    public static func commit(_ ticket: AdminTicket, resolvedAdded: [ProtectedApp] = [], record: inout HelperRecord,
                              wantedFixes: [FixID]) -> AdminCommit {
        guard ticket.need == .none else { return .refused }
        guard holds(ticket, record: record, wantedFixes: wantedFixes) else { return .stale }
        switch ticket.request {
        case .setProtected:
            guard let merge = ticket.merge, merge.addsOnly, resolvedAdded.count == merge.added.count else { return .refused }
            for (resolved, asked) in zip(resolvedAdded, merge.added) {
                guard resolved.bundleID == asked.bundleID, resolved.bundlePath == asked.bundlePath,
                      resolved.includeForeignChildren == asked.includeForeignChildren, resolved.resolvedBundlePath != nil,
                      resolved.resolvedExecutable != nil else { return .refused }
            }
            let list = merge.kept + resolvedAdded
            guard list.count <= HelperChannel.maxProtectedApps else { return .refused }
            let changed = list != record.protectedApps
            record.protectedApps = list
            return .committed(changed: changed)
        case .setEnabled(true):
            let changed = !record.enabled
            record.enabled = true
            return .committed(changed: changed)
        case .applyFixes:
            return .committed(changed: false)
        case .setEnabled(false), .manualZone, .restoreAll, .forgetWiFiNetworks, .pauseTunnelGuard, .resetBrowserCountry:
            return .refused
        }
    }
}

extension ProtectedAppResolution {
    /// Resolves the new entries of a password-free change of the list, and only those: `one` is
    /// never handed a recorded entry. All of them, or none: one that cannot be protected refuses
    /// the request, as it does with an administrator's.
    public static func resolveAdded(_ ticket: AdminTicket, resolve one: (ProtectedApp) -> Result<ProtectedApp, Failure>) -> Result<[ProtectedApp], Failure> {
        guard ticket.need == .none, let merge = ticket.merge, merge.addsOnly,
              merge.kept.count + merge.added.count <= HelperChannel.maxProtectedApps else { return .failure(.notProtectable) }
        var out: [ProtectedApp] = []
        for app in merge.added {
            switch one(app) {
            case .success(let resolved): out.append(resolved)
            case .failure(let failure): return .failure(failure)
            }
        }
        return .success(out)
    }
}

extension AdminAdmission {
    /// What is answered at once, with nothing done: "needs an administrator" for a request that
    /// needs one and came without. `nil` while the request goes on (to authd, or to its commit):
    /// its answer is how that went.
    public var reply: HelperReply? {
        switch self {
        case .needsAuthorization: return .needsAdmin
        case .free, .askAuthd: return nil
        }
    }
}

/// How the agent sends an administrative request (0.4.0): without an authorisation where the
/// request may go free, and with one (the system's dialog) only once the helper said it needs an
/// administrator. So the dialog shows exactly when the helper's own decision asks for it; the
/// agent decides nothing, and a wrong guess here costs a round trip, never a check.
public enum AdminSend: String, CaseIterable, Sendable {
    /// `HelperRequest.admin(request, authorization: .absent)`.
    case bare
    /// With an authorisation the agent made for this request (the helper has authd check it).
    case authorized

    /// The first attempt.
    public static func first(for request: AdminRequest) -> AdminSend {
        request.canBeFree ? .bare : .authorized
    }

    /// What follows the helper's reply to an attempt: one more attempt, with an authorisation,
    /// after "needs an administrator" to a bare one; otherwise `nil`, and the reply is the answer
    /// (a dialog that was cancelled is not shown again).
    public static func next(after reply: HelperReply?, to sent: AdminSend) -> AdminSend? {
        sent == .bare && reply == .needsAdmin ? .authorized : nil
    }
}
