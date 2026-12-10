import Foundation

// "Turn off Wi‑Fi while protected" (0.4.6, `FixID.wifiOffWhileProtected`, spec §2.2).
//
// The Wi‑Fi country code (802.11d) the Mac picks up from nearby access points is readable and
// cannot be rewritten (the IORegistry was not attempted, countryd's directory is root's and read
// only). The one way to keep it from following the Mac around is to have no Wi‑Fi: while
// protection is on, each Wi‑Fi interface is powered off (`networksetup -setairportpower <if> off`),
// its power before recorded in the root record (`HelperOriginals.wifiPower`, `FixTarget.wifiPower`)
// before the write.
//
// Never cut the Mac off: Wi‑Fi goes off only while a wired (not Wi‑Fi) physical service has an
// IPv4 address and the default route (`FixFacts.wiredUplink`), checked at each apply; without one
// the fix waits (`FixBlockReason.noWiredNetwork`, the window's row says it needs a wired network).
// When the wired network goes away while Wi‑Fi is off, Wi‑Fi is NOT turned on by itself: that
// would show the very country code the user asked to hide. The row says so and how to get Wi‑Fi
// back (turn the fix off).
//
// Taking it back is three-way, per interface (`FixPlan.restore` over `HelperFixes.fixRecord`):
// when protection goes off, when the fix is turned off, restore-all, uninstall, a downgrade
// (`StopTakeBack`). An interface goes back on only while it is still off (ours); one the user
// turned on meanwhile is the user's. Never turned back on at a shutdown's stop (`StopTakeBack`):
// it would come up at boot.
//
// Nothing here is carried out and nothing prints an interface's name.

/// What the helper read for one decision.
public struct WiFiPowerInput: Equatable, Sendable, CustomReflectable {
    public var wanted: Bool
    /// Protection is on (the helper's `enabled`).
    public var protectionEnabled: Bool
    /// `FixFacts.wifiPower` and `FixFacts.wiredUplink` are read.
    public var facts: FixFacts
    /// An original of the fix's is on record (`HelperOriginals.wifiPower`): Wi‑Fi is off by the fix.
    public var onRecord: Bool
    /// The record holds a later version's item ("wifiPower" in `unknownItems`): nothing is touched.
    public var laterVersion: Bool
    /// An update's probation: nothing is turned off.
    public var probation: Bool

    public init(wanted: Bool, protectionEnabled: Bool, facts: FixFacts, onRecord: Bool, laterVersion: Bool = false, probation: Bool = false) {
        self.wanted = wanted
        self.protectionEnabled = protectionEnabled
        self.facts = facts
        self.onRecord = onRecord
        self.laterVersion = laterVersion
        self.probation = probation
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum WiFiPowerRestoreReason: String, Equatable, Sendable, CaseIterable {
    case notWanted
    case protectionOff
}

/// What the fix waits for; the window says which (`HelperStatus.wifiPower`).
public enum WiFiPowerWait: String, Equatable, Codable, Sendable, CaseIterable {
    case notWanted
    /// Protection is off.
    case protectionOff
    /// No wired network carries the default route: turning Wi‑Fi off would cut the Mac off.
    case noWiredNetwork
    /// Wi‑Fi is off by the fix and the wired network has gone: Wi‑Fi stays off.
    case wiredLost
    /// The Mac has no Wi‑Fi interface.
    case noWiFi
    case unreadable
    case probation
    case laterVersion
}

public enum WiFiPowerDecision: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Record each interface's power (`HelperFixes.keepOriginals` over `WiFiPower.steps`), save,
    /// then turn these off.
    case apply(interfaces: [String])
    /// Put back, three-way, what the fix turned off (`FixPlan.restore` with `fixes: [.wifiOffWhileProtected]`).
    case restore(WiFiPowerRestoreReason)
    case inEffect
    case wait(WiFiPowerWait)

    public var description: String {
        switch self {
        case .apply(let interfaces): return "apply (\(interfaces.count) interface(s))"
        case .restore(let reason): return "restore (\(reason.rawValue))"
        case .inEffect: return "in effect"
        case .wait(let reason): return "wait (\(reason.rawValue))"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum WiFiPower {
    public static let failuresBeforeCannot = 3

    /// What `networksetup -getairportpower <if>` says: "Wi-Fi Power (en0): On". `nil` for anything
    /// else (an interface that is not Wi‑Fi, an error).
    public static func power(airportPower output: String) -> Bool? {
        for line in output.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("Wi-Fi Power (") || text.hasPrefix("AirPort Power ("), let colon = text.lastIndex(of: ":") else { continue }
            switch text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces) {
            case "On": return true
            case "Off": return false
            default: return nil
            }
        }
        return nil
    }

    /// The Wi‑Fi interfaces `networksetup -listallhardwareports` lists ("Hardware Port: Wi-Fi",
    /// "AirPort" on older systems, then "Device: en0"), each a name the commands may hold.
    public static func interfaces(hardwarePorts output: String) -> [String] {
        var out: [String] = []
        var wifi = false
        for line in output.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("Hardware Port:") {
                let port = text.dropFirst("Hardware Port:".count).trimmingCharacters(in: .whitespaces)
                wifi = port == "Wi-Fi" || port == "AirPort"
            } else if wifi, text.hasPrefix("Device:") {
                let device = text.dropFirst("Device:".count).trimmingCharacters(in: .whitespaces)
                if RouterBlock.isInterfaceName(device), !out.contains(device) { out.append(device) }
                wifi = false
            }
        }
        return out
    }

    /// `networksetup` arguments that set one interface's power; `nil` for a name the command may
    /// not hold.
    public static func arguments(interface: String, on: Bool) -> [String]? {
        guard RouterBlock.isInterfaceName(interface) else { return nil }
        return ["-setairportpower", interface, on ? "on" : "off"]
    }

    /// Why the fix cannot be carried out now: no wired network (never cut the Mac off), or Wi‑Fi
    /// could not be read. `nil` when nothing stands in its way.
    public static func blocker(_ facts: FixFacts) -> FixBlockReason? {
        guard facts.wifiPower != nil else { return .unreadable }
        return facts.wiredUplink == true ? nil : .noWiredNetwork
    }

    /// The steps that turn the powered interfaces off, in the order of their names.
    public static func steps(_ facts: FixFacts) -> [FixStep] {
        let power = facts.wifiPower ?? [:]
        return power.keys.sorted().filter { power[$0] == true && RouterBlock.isInterfaceName($0) }.map {
            FixStep(fix: .wifiOffWhileProtected, target: .wifiPower(interface: $0), original: .flag(true), value: .flag(false))
        }
    }

    /// What to do now. Taking back is never held up by probation; only a later version's item is
    /// never touched.
    public static func decide(_ input: WiFiPowerInput) -> WiFiPowerDecision {
        guard !input.laterVersion else { return .wait(.laterVersion) }
        guard input.wanted else { return input.onRecord ? .restore(.notWanted) : .wait(.notWanted) }
        guard input.protectionEnabled else { return input.onRecord ? .restore(.protectionOff) : .wait(.protectionOff) }
        guard let power = input.facts.wifiPower else { return .wait(.unreadable) }
        guard !power.isEmpty else { return .wait(.noWiFi) }
        let wired = input.facts.wiredUplink == true
        let on = steps(input.facts).compactMap { step -> String? in
            if case .wifiPower(let interface) = step.target { return interface }
            return nil
        }
        // Off by the fix and the cable gone: stays off, and says so.
        if !wired && input.onRecord { return .wait(.wiredLost) }
        guard !on.isEmpty else { return .inEffect }
        guard wired else { return .wait(.noWiredNetwork) }
        guard !input.probation else { return .wait(.probation) }
        return .apply(interfaces: on)
    }

    /// Where the fix stands, `nil` when it is not wanted.
    public static func status(_ decision: WiFiPowerDecision, wanted: Bool, failures: Int) -> FixStatus? {
        guard wanted else { return nil }
        if decision == .inEffect { return .applied }
        return failures >= failuresBeforeCannot ? .cannotOnThisMac : .pending
    }

    /// What the window is told the fix waits for; `nil` while in effect, not wanted, or being
    /// applied or taken back.
    public static func waitReason(_ decision: WiFiPowerDecision) -> WiFiPowerWait? {
        switch decision {
        case .wait(.notWanted): return nil
        case .wait(let reason): return reason
        case .restore(.protectionOff): return .protectionOff
        case .restore(.notWanted), .apply, .inEffect: return nil
        }
    }
}
