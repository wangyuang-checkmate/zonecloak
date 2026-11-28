import Foundation

/// A property-list value, as far as the tool writes any: browser policy keys and the like.
public indirect enum PlistValue: Equatable, Codable, Sendable {
    case string(String)
    case int(Int)
    case bool(Bool)
    case double(Double)
    case array([PlistValue])
    case dict([String: PlistValue])
}

/// One thing outside the tool's own files that the tool may write.
public enum OwnedTarget: Hashable, Codable, Sendable {
    /// A user-level preference. `subkey` addresses one entry of a dictionary-valued key, so that a
    /// dictionary shared with others (Firefox's "Preferences" policy) is owned entry by entry.
    case preference(domain: String, key: String, subkey: String?)
    /// A variable in the login session's environment.
    case sessionEnv(name: String)
    case loginItem
}

/// The record of one external write: what was there before, and what the tool put there.
public struct ManifestEntry: Equatable, Codable, Sendable {
    public var target: OwnedTarget
    /// The value found before the first write, or `nil` when there was none.
    public var prior: PlistValue?
    public var ours: PlistValue
    public var writtenAt: Timestamp

    public init(target: OwnedTarget, prior: PlistValue?, ours: PlistValue, writtenAt: Timestamp) {
        self.target = target
        self.prior = prior
        self.ours = ours
        self.writtenAt = writtenAt
    }
}

public enum ManifestOp: Equatable, Sendable {
    /// Set the outside value to ours.
    case write(OwnedTarget, PlistValue)
    /// Put back what was there before; `nil` means the key did not exist and is removed.
    case restore(OwnedTarget, PlistValue?)

    public var target: OwnedTarget {
        switch self {
        case .write(let target, _), .restore(let target, _): return target
        }
    }
}

extension OwnedTarget {
    /// A short name for reports: the preference key with its domain, the variable, or the login item.
    public var displayName: String {
        switch self {
        case .loginItem: return "login item"
        case .sessionEnv(let name): return "session variable \(name)"
        case .preference(let domain, let key, let subkey): return subkey.map { "\(domain) \(key).\($0)" } ?? "\(domain) \(key)"
        }
    }
}

/// A target the tool wrote, but whose current value is neither what the tool wrote nor what was there before.
public struct ManifestConflict: Equatable, Sendable {
    public var target: OwnedTarget
    public var ours: PlistValue
    public var found: PlistValue?

    public init(target: OwnedTarget, ours: PlistValue, found: PlistValue?) {
        self.target = target
        self.ours = ours
        self.found = found
    }
}

/// What has to happen to bring the outside world to a desired state, in the order it must happen.
public struct ManifestPlan: Equatable, Sendable {
    /// Entries to write to the manifest on disk BEFORE any operation is carried out.
    public var record: [ManifestEntry] = []
    public var ops: [ManifestOp] = []
    /// Entries to drop from the manifest once the operations have succeeded.
    public var forget: [OwnedTarget] = []
    /// Our writes that somebody changed since: left alone and reported.
    public var conflicts: [ManifestConflict] = []
    /// Wanted targets that somebody else holds with a different value: never overwritten.
    public var foreign: [OwnedTarget] = []

    public init() {}

    public var isClean: Bool { conflicts.isEmpty && foreign.isEmpty }
}

/// The ownership manifest: every external change the tool makes is journalled here first, with the
/// value it replaced, so that it can be undone exactly and only while it is still the tool's own.
///
/// The rule for undoing is a three-way comparison of prior value, our value and current value:
/// the prior value is put back only while the current value still equals ours. If somebody changed
/// it since, it is theirs now; the tool leaves it and reports it.
public struct Manifest: Equatable, Codable, Sendable {
    public var entries: [ManifestEntry] = []

    public init() {}

    public func entry(for target: OwnedTarget) -> ManifestEntry? {
        entries.first { $0.target == target }
    }

    /// Plans the step from the current outside state to `desired`. "Restore everything" is `desired: [:]`.
    public func plan(desired: [OwnedTarget: PlistValue], current: (OwnedTarget) -> PlistValue?, now: Timestamp) -> ManifestPlan {
        var plan = ManifestPlan()
        let targets = Set(desired.keys).union(entries.map(\.target)).sorted { Manifest.order($0) < Manifest.order($1) }

        for target in targets {
            let wanted = desired[target]
            let found = current(target)
            let existing = entry(for: target)

            switch (wanted, existing) {
            case (let wanted?, nil):
                if found == wanted {
                    // Already as wanted, but not by us: nothing to do, and nothing to undo later.
                    continue
                }
                if found != nil {
                    plan.foreign.append(target)
                    continue
                }
                plan.record.append(ManifestEntry(target: target, prior: nil, ours: wanted, writtenAt: now))
                plan.ops.append(.write(target, wanted))

            case (let wanted?, let existing?):
                if found == wanted {
                    if existing.ours != wanted {
                        // The outside already has the new value; remember it as ours.
                        plan.record.append(ManifestEntry(target: target, prior: existing.prior, ours: wanted, writtenAt: now))
                    }
                    continue
                }
                // Still ours and another value is wanted now (a different WebRTC mode, say), or the
                // value is what it was before us: the journalled write never took place, or was undone.
                // Either way writing is safe. Anything else was put there by somebody else.
                guard found == existing.ours || found == existing.prior else {
                    plan.conflicts.append(ManifestConflict(target: target, ours: existing.ours, found: found))
                    continue
                }
                plan.record.append(ManifestEntry(target: target, prior: existing.prior, ours: wanted, writtenAt: now))
                plan.ops.append(.write(target, wanted))

            case (nil, let existing?):
                if found == existing.ours {
                    plan.ops.append(.restore(target, existing.prior))
                    plan.forget.append(target)
                } else if found == existing.prior {
                    // Already back to what it was.
                    plan.forget.append(target)
                } else {
                    plan.conflicts.append(ManifestConflict(target: target, ours: existing.ours, found: found))
                }

            case (nil, nil):
                continue
            }
        }
        return plan
    }

    /// Applies the bookkeeping half of a plan step: call with `plan.record` before the operations run.
    public mutating func record(_ newEntries: [ManifestEntry]) {
        for entry in newEntries {
            entries.removeAll { $0.target == entry.target }
            entries.append(entry)
        }
    }

    /// Call with `plan.forget` after the operations have succeeded.
    public mutating func forget(_ targets: [OwnedTarget]) {
        entries.removeAll { targets.contains($0.target) }
    }

    /// A stable order, so that plans and files do not depend on dictionary iteration order.
    static func order(_ target: OwnedTarget) -> String {
        switch target {
        case .loginItem: return "0"
        case .sessionEnv(let name): return "1/\(name)"
        case .preference(let domain, let key, let subkey): return "2/\(domain)/\(key)/\(subkey ?? "")"
        }
    }
}
