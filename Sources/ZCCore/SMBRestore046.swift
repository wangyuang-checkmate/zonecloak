import Foundation

// 0.4.6, round 7 of the review of the macOS layer (z3 on macOS 27, main f4256be5): the uninstall left
// both SMB keys as netbiosd's derivation of the restored computer name instead of the recorded
// originals. netbiosd follows a name that went back in more than one step and later than the first
// reading that showed a change, and the record no longer said which name the keys were derived from
// once the names were forgotten (the stop reads no names at all).

/// The computer name and the local host name as they read when the SMB originals were recorded
/// (`HelperOriginals.smbNamesAtRecording`): the names netbiosd derived the recorded values from,
/// and the ones it derives its own from again once the names are back. A name of the fix's (the
/// generic one, or a numbered form) is never one of them: the recorded original of that name
/// stands for it (`HelperFixes.keepSMBOriginals`). Never logged.
public struct SMBRecordingNames: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    public var computerName: String?
    public var localHostName: String?

    public init(computerName: String?, localHostName: String?) {
        self.computerName = computerName
        self.localHostName = localHostName
    }

    /// The names there are, the computer name first.
    public var names: [String] { [computerName, localHostName].compactMap { $0 } }

    private enum CodingKeys: String, CodingKey {
        case computerName, localHostName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        computerName = try container.decodeIfPresent(String.self, forKey: .computerName)
        localHostName = try container.decodeIfPresent(String.self, forKey: .localHostName)
    }

    // A name not read is left out of the file.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(computerName, forKey: .computerName)
        try container.encodeIfPresent(localHostName, forKey: .localHostName)
    }

    public var description: String { "names at the recording (\(names.count))" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

extension FixTarget {
    /// The target's name for a log line: a fixed word, never a value of the Mac's (no service, no
    /// interface, no domain, no key). One per case.
    public var label: String {
        switch self {
        case .locationServices: return "locationServices"
        case .automaticZone: return "automaticZone"
        case .cityKey: return "cityKey"
        case .ipv6: return "ipv6"
        case .computerName: return "computerName"
        case .localHostName: return "localHostName"
        case .hostName: return "hostName"
        case .regionFormat: return "regionFormat"
        case .preferredLanguages: return "preferredLanguages"
        case .ipconfigVerbose: return "ipconfigVerbose"
        case .dnsServers: return "dnsServers"
        case .ipconfigHideWiFiInfo: return "ipconfigHideWiFiInfo"
        case .timeServer: return "timeServer"
        case .wifiPower: return "wifiPower"
        case .smbNetBIOSName: return "smbNetBIOSName"
        case .smbServerDescription: return "smbServerDescription"
        case .browserPolicy: return "browserPolicy"
        }
    }
}

extension HelperFixes {
    // MARK: The names at the recording

    /// The names to record with the SMB originals (`smbNamesAtRecording`), from `facts`: a name
    /// that reads as the fix's (the generic one, or a numbered form) stands for nothing of the
    /// person's, and the recorded original of that name stands in for it (a Mac on which the fix
    /// was on before, whose SMB keys read the person's again while the names are still generic:
    /// written so by hand, or by an earlier 0.4.6 build's stop, which took the SMB keys back; no
    /// stop does since round 8). `nil` when neither is known.
    static func smbRecordingNames(_ facts: FixFacts, originals: HelperOriginals) -> SMBRecordingNames? {
        let generic = FixPlan.genericName(modelFamily: facts.modelFamily)
        let local = FixPlan.localHostName(from: generic)
        func name(_ found: String?, ours: (String) -> Bool, recorded: HelperOriginals.Entry<String>?) -> String? {
            if let found = found, !ours(found) { return found }
            return recorded?.value
        }
        let names = SMBRecordingNames(
            computerName: name(facts.names?.computerName, ours: { $0 == generic || FixPlan.isNumbered($0, generic, open: " (", close: ")") },
                               recorded: originals.computerName),
            localHostName: name(facts.names?.localHostName, ours: { $0 == local || FixPlan.isNumbered($0, local, open: "-", close: "") },
                                recorded: originals.localHostName))
        return names.names.isEmpty ? nil : names
    }

    /// Whether `found`, a value of an SMB key with `original` on record, is the helper's doing:
    /// the generic name's (`FixPlan.isSMBOurs`), or netbiosd's derivation of a name at the
    /// recording (the same forms of it), which it writes once that name is back. The original
    /// itself is not (back as it was). Any other value is the person's.
    public static func smbHeldOurs(_ found: String, original: String?, generic: String, namesAtRecording: SMBRecordingNames?) -> Bool {
        if FixPlan.isSMBOurs(found, generic: generic) { return true }
        guard found != original else { return false }
        return (namesAtRecording?.names ?? []).contains { FixPlan.isSMBOurs(found, generic: $0) }
    }

    // MARK: netbiosd after the names went back

    /// One reading of the SMB keys while netbiosd follows the restored names: `at` in seconds of a
    /// clock that is never set back, `names` `nil` when unreadable.
    public struct NetbiosdReading: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        public var at: Double
        public var names: FixFacts.SMBNames?

        public init(at: Double, names: FixFacts.SMBNames?) {
            self.at = at
            self.names = names
        }

        public var description: String { "reading (\(names == nil ? "unreadable" : "read"))" }
        public var customMirror: Mirror { Mirror(self, children: []) }
    }

    public enum NetbiosdWait: String, Equatable, Sendable {
        /// Read again in a second.
        case wait
        /// netbiosd is done: judge the keys by the last reading.
        case settled
        /// `netbiosdRestoreWait` is spent: judge them anyway.
        case outOfTime
    }

    /// How long two readings that agree must lie apart for netbiosd to count as done.
    public static let netbiosdSteady: Double = 3
    /// The longest wait after the names went back.
    public static let netbiosdRestoreWait: Double = netbiosdFollow + 5

    /// Whether netbiosd is done following the restored names (round 7): every key that is set has
    /// left the generic name's forms (`FixPlan.isSMBOurs`), and the last reading agrees with every
    /// one back to one at least `netbiosdSteady` older, and netbiosd was seen to change a key or had
    /// all of `netbiosdFollow` since `start`. Round 6 judged at the first reading that
    /// was not all generic, and netbiosd, which follows in more than one step, wrote over the
    /// restore after it. Out of time at `netbiosdRestoreWait` after `start` unless settled.
    public static func netbiosdSettled(readings: [NetbiosdReading], generic: String, start: Double) -> NetbiosdWait {
        guard let last = readings.last else { return .wait }
        if let names = last.names,
           ![names.netBIOSName, names.serverDescription].compactMap({ $0 }).contains(where: { FixPlan.isSMBOurs($0, generic: generic) }) {
            // netbiosd must have been seen to act (a reading differs from the first one), or have had
            // all of `netbiosdFollow` since `start`: keys that read as non-generic from the first
            // reading on (an original that held while the names were generic) may still be written
            // over by its follow (review of round 7).
            let acted = readings.contains { $0.names != readings.first?.names }
            if acted || last.at - start >= netbiosdFollow {
                for reading in readings.reversed() {
                    guard reading.names == names else { break }
                    if last.at - reading.at >= netbiosdSteady { return .settled }
                }
            }
        }
        return last.at - start >= netbiosdRestoreWait ? .outOfTime : .wait
    }

    /// Whether a restore waits for netbiosd after the names went back (round 7): a name goes back
    /// and an SMB key is on record, whatever the first reading planned for the key. A key read as
    /// its original before the names went back is written over by netbiosd's follow after it.
    public static func restoreWaitsForNetbiosd(_ steps: [FixStep], record: FixRecord) -> Bool {
        let names: Set<FixTarget> = [.computerName, .localHostName]
        let smb: Set<FixTarget> = [.smbNetBIOSName, .smbServerDescription]
        return steps.contains { names.contains($0.target) } && record.entries.contains { smb.contains($0.target) }
    }

    // MARK: Written again

    /// How many more times an SMB key netbiosd wrote over after its restore is written again.
    public static let smbRewriteLimit = 2

    /// Whether an SMB key written back to `original` is to be written again (round 7): read after
    /// the write, it holds a form of the generic name or of a name at the recording instead, which
    /// netbiosd wrote over it. The original read is done; a value of any other shape, or none where
    /// there was one, is somebody else's and is left.
    ///
    /// `withinFollow`: read within netbiosd's follow of the write (`netbiosdFollow` after it), when
    /// any value other than the original is netbiosd's, whatever its shape (z3 on macOS 27,
    /// f0a6c8c0: netbiosd's own value for a long name is no spelling of it). None where there was
    /// one is still somebody else's.
    public static func smbRewrite(original: String?, found: String?, generic: String, namesAtRecording: SMBRecordingNames?,
                                  withinFollow: Bool = false) -> Bool {
        guard let found = found, found != original else { return false }
        if withinFollow { return true }
        return smbHeldOurs(found, original: original, generic: generic, namesAtRecording: namesAtRecording)
    }

    /// The SMB keys netbiosd changed in its follow of names a restore wrote back: those whose value
    /// differs between `before` (read before the names were written) and `after` (read once
    /// netbiosd settled) and that hold a value now. Nothing when either reading could not be made.
    public static func netbiosdWrote(before: FixFacts.SMBNames?, after: FixFacts.SMBNames?) -> Set<FixTarget> {
        guard let before = before, let after = after else { return [] }
        var wrote: Set<FixTarget> = []
        if let now = after.netBIOSName, now != before.netBIOSName { wrote.insert(.smbNetBIOSName) }
        if let now = after.serverDescription, now != before.serverDescription { wrote.insert(.smbServerDescription) }
        return wrote
    }

    /// The SMB steps of a restore to carry out again after a reading taken once they were made
    /// (round 7): those whose key netbiosd wrote over (`smbRewrite`, against the step's value, the
    /// original), each at most `smbRewriteLimit` times (`rewritten`: how often each was written
    /// again so far). None from a reading that could not be made, and none of another target.
    public static func smbRewrites(written: [FixStep], found: FixFacts.SMBNames?, generic: String, namesAtRecording: SMBRecordingNames?,
                                   rewritten: [FixTarget: Int], withinFollow: Bool = false) -> [FixStep] {
        guard let found = found else { return [] }
        return written.filter { step in
            guard (rewritten[step.target] ?? 0) < smbRewriteLimit else { return false }
            let original: String?
            switch step.value {
            case .text(let text): original = text
            case .absent: original = nil
            default: return false
            }
            let value: String?
            switch step.target {
            case .smbNetBIOSName: value = found.netBIOSName
            case .smbServerDescription: value = found.serverDescription
            default: return false
            }
            return smbRewrite(original: original, found: value, generic: generic, namesAtRecording: namesAtRecording,
                              withinFollow: withinFollow)
        }
    }

    // MARK: The log

    /// The log line of settings found changed by somebody since: their labels (`FixTarget.label`),
    /// each once, in order; never a value. `nil` when there are none.
    public static func conflictsLine(_ conflicts: [FixConflict]) -> String? {
        var labels: [String] = []
        for conflict in conflicts where !labels.contains(conflict.target.label) { labels.append(conflict.target.label) }
        return labels.isEmpty ? nil : "conflicts: " + labels.joined(separator: ", ")
    }
}
