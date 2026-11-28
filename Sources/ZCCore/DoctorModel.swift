import Foundation

/// The self-check as data: which checks ran, what they found, and the report people paste back.
///
/// The report is written so that it can be shared: zones appear only as "target", "real" or
/// "other", and nothing in it is an address, a user name or a path. The macOS layer runs the
/// checks; everything that judges a result or prints it is here, so it is tested on Linux.

public enum Verdict: String, Codable, Sendable {
    case pass
    case fail
    case inconclusive
    case skipped
    /// A fact worth reporting that is neither good nor bad.
    case info
}

public enum DoctorCheckID: String, Codable, Sendable, CaseIterable {
    case launchZone
    case launchControl
    case webZone
    case readBack
    case readBackOther
    case quit
    case session
    case browser
    case loginItem
    case location
}

public struct DoctorCheck: Equatable, Codable, Sendable {
    public var id: DoctorCheckID
    /// What the check was about when there are several of one kind (a browser's name).
    public var subject: String?
    public var verdict: Verdict
    /// Short language-neutral facts such as "libc=target". Already free of anything private.
    public var facts: [String]

    public init(_ id: DoctorCheckID, _ verdict: Verdict, facts: [String] = [], subject: String? = nil) {
        self.id = id
        self.subject = subject
        self.verdict = verdict
        self.facts = facts
    }
}

public enum SIPState: String, Codable, Sendable {
    case enabled
    case disabled
    case unknown

    /// Reads the answer of `csrutil status`. Only its two plain answers count: "System Integrity
    /// Protection status: enabled." and the same with "disabled". When the line says anything
    /// more than that word, the protection is neither simply on nor simply off, and a report
    /// from such a Mac must not be counted as one made with the protection on.
    public static func parse(_ output: String) -> SIPState {
        let marker = "system integrity protection status:"
        for line in output.lowercased().split(whereSeparator: \.isNewline) {
            guard let found = line.range(of: marker) else { continue }
            var answer = line[found.upperBound...].trimmingCharacters(in: .whitespaces)
            if answer.hasSuffix(".") { answer.removeLast() }
            switch answer {
            case "enabled": return .enabled
            case "disabled": return .disabled
            default: return .unknown
            }
        }
        return .unknown
    }
}

public struct DoctorReport: Equatable, Codable, Sendable {
    public var toolVersion: String
    public var osVersion: String
    public var osBuild: String
    public var architecture: String
    public var sip: SIPState
    /// The OS is newer than anything continuous integration has run on.
    public var aboveTested: Bool
    public var checks: [DoctorCheck]
    /// Names of the external settings the tool currently owns (preference keys, session variables, the login item).
    /// They come from the manifest; the report prints only those in `ownableNames`.
    public var owned: [String]

    /// The name of everything outside its own files that any version of this code writes. The
    /// manifest is a file other processes can write into, so a name from it is printed only when
    /// it is one of these: anything else could be a path or whatever else somebody put there.
    static let ownableNames: Set<String> = {
        let always: [OwnedTarget] = [.loginItem, .sessionEnv(name: "TZ"), .sessionEnv(name: "__XPC_TZ")]
        return Set((always + Adapters.everWritten.map(\.target)).map(\.displayName))
    }()

    public init(toolVersion: String, osVersion: String, osBuild: String, architecture: String, sip: SIPState,
                aboveTested: Bool, checks: [DoctorCheck], owned: [String] = []) {
        self.toolVersion = toolVersion
        self.osVersion = osVersion
        self.osBuild = osBuild
        self.architecture = architecture
        self.sip = sip
        self.aboveTested = aboveTested
        self.checks = checks
        self.owned = owned
    }

    /// The mechanism everything rests on works, and nothing that ran failed.
    public var passed: Bool {
        checks.contains { $0.id == .launchZone && $0.verdict == .pass } && !checks.contains { $0.verdict == .fail }
    }

    public func render(_ language: Language) -> String {
        func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String { Strings.text(key, language, parameters) }
        var lines: [String] = []
        lines.append(t(.doctorTitle, ["version": toolVersion]))
        let sipText: String
        switch sip {
        case .enabled: sipText = t(.sipEnabled)
        case .disabled: sipText = t(.sipDisabled)
        case .unknown: sipText = t(.sipUnknown)
        }
        lines.append(t(.doctorHost, ["os": osVersion, "build": osBuild, "arch": architecture, "sip": sipText]))
        if aboveTested {
            lines.append(t(.doctorAboveTested, ["tested": Compatibility.highestTestedOS.map(String.init).joined(separator: ".")]))
        }
        lines.append("")
        for check in checks {
            let verdict: String
            switch check.verdict {
            case .pass: verdict = t(.verdictPass)
            case .fail: verdict = t(.verdictFail)
            case .inconclusive: verdict = t(.verdictInconclusive)
            case .skipped: verdict = t(.verdictSkipped)
            case .info: verdict = t(.verdictInfo)
            }
            var line = "[\(verdict)] \(t(DoctorReport.titleKey(check.id), ["subject": check.subject ?? ""]))"
            if !check.facts.isEmpty { line += "  (" + check.facts.joined(separator: ", ") + ")" }
            lines.append(line)
        }
        lines.append("")
        var names = owned.filter { DoctorReport.ownableNames.contains($0) }
        // What is not one of the tool's own names is counted, never shown.
        if names.count < owned.count { names.append("\(owned.count - names.count) not recognised") }
        if !names.isEmpty { lines.append(t(.doctorOwned, ["targets": names.joined(separator: ", ")])) }
        lines.append(t(passed ? .doctorSummaryPass : .doctorSummaryFail))
        lines.append(t(.doctorPrivacy))
        return lines.joined(separator: "\n")
    }

    static func titleKey(_ id: DoctorCheckID) -> StringKey {
        switch id {
        case .launchZone: return .checkLaunchZone
        case .launchControl: return .checkLaunchControl
        case .webZone: return .checkWebZone
        case .readBack: return .checkReadBack
        case .readBackOther: return .checkReadBackOther
        case .quit: return .checkQuit
        case .session: return .checkSession
        case .browser: return .checkBrowser
        case .loginItem: return .checkLoginItem
        case .location: return .checkLocation
        }
    }
}

/// What the canary (ZCProbe) writes about itself. Only the fields the checks use.
public struct CanaryReport: Equatable, Decodable, Sendable {
    public struct FoundationZone: Equatable, Decodable, Sendable {
        public var zone: String
        public var offsetSeconds: Int
    }
    public struct LibcZone: Equatable, Decodable, Sendable {
        public var abbreviation: String
        public var gmtoffSeconds: Int
    }
    public struct WebZone: Equatable, Decodable, Sendable {
        public var zone: String?
        public var offsetMinutes: Int?
        public var error: String?
    }

    /// TZ, __XPC_TZ and TZFILE as the canary saw them; absent ones are null.
    public var environment: [String: String?]
    public var foundation: FoundationZone
    public var libc: LibcZone
    public var webkit: WebZone?
    public var pid: Int
    public var parentPid: Int?

    public static func decode(_ data: Data) -> CanaryReport? {
        try? JSONDecoder().decode(CanaryReport.self, from: data)
    }

    public var tz: String? { environment["TZ"] ?? nil }
    public var xpcTZ: String? { environment["__XPC_TZ"] ?? nil }
    public var hasTZFILE: Bool { (environment["TZFILE"] ?? nil) != nil }
}

/// Judges what the checks observed. `target` is the zone the self-check injects, `real` the system zone.
public enum DoctorEvaluator {

    /// How a zone is written in the report.
    public static func label(_ zone: String?, target: ZoneID, real: ZoneID) -> String {
        guard let zone = zone, !zone.isEmpty else { return "none" }
        if ZoneCatalog.equivalent(zone, target) { return "target" }
        if ZoneCatalog.equivalent(zone, real) { return "real" }
        return "other"
    }

    /// A zone to inject that cannot be mistaken for the real one: different name and different offset right now.
    /// libc is judged by its offset alone, so when the real zone's offset is not known no candidate
    /// can be told apart from it, and there is no test zone.
    public static func pickTestZone(real: ZoneID, offsetSeconds: (ZoneID) -> Int?,
                                    candidates: [ZoneID] = ["Asia/Tokyo", "America/New_York", "Europe/Berlin"]) -> ZoneID? {
        guard let realOffset = offsetSeconds(real) else { return nil }
        return candidates.first { candidate in
            guard !ZoneCatalog.equivalent(candidate, real), let offset = offsetSeconds(candidate) else { return false }
            return offset != realOffset
        }
    }

    /// The canary was started with TZ and __XPC_TZ set to `target`. `control` is the canary that
    /// was started with no zone: when that one already shows the target zone or its offset, the
    /// same reading here proves nothing, and the check says so instead of passing.
    public static func launchZone(_ report: CanaryReport?, control: CanaryReport? = nil, target: ZoneID, targetOffset: Int,
                                  real: ZoneID) -> DoctorCheck {
        guard let report = report else { return DoctorCheck(.launchZone, .inconclusive, facts: ["canary=no-report"]) }
        let named = ZoneCatalog.equivalent(report.foundation.zone, target)
        let foundationOK = named && report.foundation.offsetSeconds == targetOffset
        let libcOK = report.libc.gmtoffSeconds == targetOffset
        var facts = [
            "env=" + label(report.tz, target: target, real: real),
            // The right name with a wrong offset fails: the fact must not read as if all were well.
            "foundation=" + (named && !foundationOK ? "target-name-wrong-offset" : label(report.foundation.zone, target: target, real: real)),
            "libc=" + (libcOK ? "target" : "not-target"),
        ]
        if report.hasTZFILE { facts.append("TZFILE=set") }
        guard foundationOK && libcOK else { return DoctorCheck(.launchZone, .fail, facts: facts) }
        if let control = control,
           ZoneCatalog.equivalent(control.foundation.zone, target) || control.libc.gmtoffSeconds == targetOffset {
            return DoctorCheck(.launchZone, .inconclusive, facts: facts + ["control=also-target"])
        }
        return DoctorCheck(.launchZone, .pass, facts: facts)
    }

    /// The canary was started with no zone at all: it must read the real one, or the test above proves nothing.
    public static func launchControl(_ report: CanaryReport?, target: ZoneID, real: ZoneID) -> DoctorCheck {
        guard let report = report else { return DoctorCheck(.launchControl, .inconclusive, facts: ["canary=no-report"]) }
        var facts = [
            "env=" + label(report.tz, target: target, real: real),
            "foundation=" + label(report.foundation.zone, target: target, real: real),
        ]
        if report.hasTZFILE { facts.append("TZFILE=set") }
        if report.tz != nil {
            // Something else already puts a zone into every process (a session variable, for example).
            return DoctorCheck(.launchControl, .inconclusive, facts: facts + ["environment-already-has-TZ"])
        }
        let clean = ZoneCatalog.equivalent(report.foundation.zone, real)
        return DoctorCheck(.launchControl, clean ? .pass : .inconclusive, facts: facts)
    }

    public static func webZone(_ report: CanaryReport?, control: CanaryReport?, target: ZoneID, targetOffset: Int,
                               real: ZoneID) -> DoctorCheck {
        guard let web = report?.webkit, let zone = web.zone else {
            // Only that there was an error is reported: its text can name files.
            let reason = report?.webkit?.error.map { _ in "webview=error" } ?? "webview=no-report"
            return DoctorCheck(.webZone, .inconclusive, facts: [reason])
        }
        let named = ZoneCatalog.equivalent(zone, target)
        let ok = named && web.offsetMinutes == -targetOffset / 60
        var facts = ["web=" + (named && !ok ? "target-name-wrong-offset" : label(zone, target: target, real: real))]
        var controlShowsTarget = false
        if let controlZone = control?.webkit?.zone {
            facts.append("control=" + label(controlZone, target: target, real: real))
            controlShowsTarget = ZoneCatalog.equivalent(controlZone, target)
        }
        guard ok else {
            // Which half failed: the variable for web content never arrived, or it arrived and
            // the page did not go by it. The two call for different answers.
            facts.append("xpc-variable=" + label(report?.xpcTZ, target: target, real: real))
            return DoctorCheck(.webZone, .fail, facts: facts)
        }
        // A page that shows the target zone without having been given it says nothing about what was given.
        return DoctorCheck(.webZone, controlShowsTarget ? .inconclusive : .pass, facts: facts)
    }

    /// Whether the environment of a process can be read back from outside. Not being able to is
    /// expected for protected targets and is not a failure: the engine then relies on its ledger.
    public static func readBack(_ id: DoctorCheckID, _ env: EnvRead?, target: ZoneID, real: ZoneID, expectTarget: Bool) -> DoctorCheck {
        switch env {
        case .none:
            return DoctorCheck(id, .inconclusive, facts: ["process=gone"])
        case .some(.unreadable):
            return DoctorCheck(id, .info, facts: ["environment=unreadable"])
        case .some(.readable(let tz, let hasTZFILE)):
            var facts = ["environment=readable", "TZ=" + label(tz, target: target, real: real)]
            if hasTZFILE { facts.append("TZFILE=set") }
            if expectTarget {
                let ok = tz.map { ZoneCatalog.equivalent($0, target) } ?? false
                return DoctorCheck(id, ok ? .pass : .fail, facts: facts)
            }
            return DoctorCheck(id, .info, facts: facts)
        }
    }

    public static func quit(accepted: Bool?, exitedAfter: Double?, limit: Double) -> DoctorCheck {
        guard let accepted = accepted else { return DoctorCheck(.quit, .inconclusive, facts: ["target=not-started"]) }
        guard accepted else { return DoctorCheck(.quit, .fail, facts: ["request=refused"]) }
        guard let seconds = exitedAfter else {
            return DoctorCheck(.quit, .fail, facts: ["request=accepted", "exit=none-within-\(Int(limit))s"])
        }
        return DoctorCheck(.quit, .pass, facts: ["request=accepted", String(format: "exit=%.1fs", seconds)])
    }

    /// Scope B's premise, from three canaries: one started plainly while the session variable was
    /// set, one started with an explicit other zone at that time, and one after it was removed.
    public static func session(setSucceeded: Bool, inherited: CanaryReport?, explicit: CanaryReport?, after: CanaryReport?,
                               target: ZoneID, other: ZoneID, real: ZoneID) -> DoctorCheck {
        guard setSucceeded else { return DoctorCheck(.session, .fail, facts: ["setenv=failed"]) }
        guard let inherited = inherited, let explicit = explicit, let after = after else {
            return DoctorCheck(.session, .inconclusive, facts: ["canary=no-report"])
        }
        let inherits = ZoneCatalog.equivalent(inherited.foundation.zone, target)
        let webInherits = inherited.webkit?.zone.map { ZoneCatalog.equivalent($0, target) }
        let explicitWins = ZoneCatalog.equivalent(explicit.foundation.zone, other)
        // Both variables must be gone again: the one for web content is as much a leftover as the other.
        let clean = after.tz == nil && after.xpcTZ == nil && ZoneCatalog.equivalent(after.foundation.zone, real)
        var facts = ["inherited=" + (inherits ? "yes" : "no"), "explicit-wins=" + (explicitWins ? "yes" : "no"),
                     "clean-after=" + (clean ? "yes" : "no"),
                     "web-inherited=" + (webInherits.map { $0 ? "yes" : "no" } ?? "unknown")]
        if inherited.hasTZFILE { facts.append("TZFILE=set") }
        guard inherits && explicitWins && clean && webInherits != false && !inherited.hasTZFILE else {
            return DoctorCheck(.session, .fail, facts: facts)
        }
        // The premise is about web content too. Where that was not seen, the rest does not make it a pass.
        return DoctorCheck(.session, webInherits == nil ? .inconclusive : .pass, facts: facts)
    }
}
