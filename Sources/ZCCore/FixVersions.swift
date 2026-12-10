import Foundation

// Which version of the other side knows what (0.4.5): a gate per fix and per wire field.
//
// `HelperStatus` and `HelperRequest` decode strictly in every version up to 0.4.4: a fix, a status
// or a field the reader does not know makes the whole message unreadable. So:
//
// - a fix is sent (`AdminRequest.applyFixes`) only to a helper that knows it (`helperKnows`); the
//   helper puts a fix newer than its oldest agent on the wire only while it is wanted
//   (`HelperFixes.onWireOnlyWhenWanted`), which only an agent that knows it can have asked for;
// - a field the status gained after 0.4.4 is put on the wire only for an agent that said, in its
//   last heartbeat, that it is of a version that reads it (`agentReads`). An agent that has not
//   said, or says something that is no version, gets the status as 0.4.4 knew it;
// - so a fix the agent's status could not name is never taken back by the agent's `applyFixes`
//   (`keepingUnseen`): leaving out what it never saw is no choice.
//
// `DNSFollow.helperKnowsFix` (0.4.4) is the first of these gates; it goes through here now.

/// A version as the gates compare them: major, minor, patch.
public typealias VersionTriple = (Int, Int, Int)

/// What a field of the status needs the agent to know.
public enum StatusField: String, CaseIterable, Sendable {
    /// Whether the router answered a NAT-PMP request for the public address (0.4.5,
    /// `HelperStatus.routerAnswers`).
    case routerAnswers
    /// Where the region fix's kernel extension stands (0.4.5, `HelperStatus.regionKext`).
    case regionKext
    /// What the tunnel guard waits for (0.4.6, `HelperStatus.tunnelGuard`).
    case tunnelGuard
    /// What Wi‑Fi off waits for (0.4.6, `HelperStatus.wifiPower`).
    case wifiPower
    /// Whether a wired network is up now (0.4.6, `HelperStatus.wiredNetwork`).
    case wiredNetwork
    /// When the tunnel guard's apply that waits for its confirmation was loaded (0.4.6,
    /// `HelperStatus.tunnelGuardApplied`).
    case tunnelGuardApplied
}

public enum FixVersions {
    /// The first version of the helper that knows each fix; the ones from before 0.4.4 are known
    /// to every helper the window can meet (0.3.0 and later).
    public static func firstVersion(_ fix: FixID) -> VersionTriple {
        switch fix {
        case .systemDNSFollowsVPN: return (0, 4, 4)
        case .localNetworkDetailsHidden, .routerAddressQueriesBlocked, .neutralTimeServer, .deviceRegionFollowsExit: return (0, 4, 5)
        case .tunnelOutsideBlocked, .wifiOffWhileProtected, .browserWebRTCPolicy: return (0, 4, 6)
        case .locationServicesOff, .automaticZoneOff, .cityKeysRemoved, .ipv6OffOnPhysical, .genericComputerName, .regionFollowsExit,
             .ipconfigVerboseOff:
            return (0, 3, 0)
        }
    }

    /// The first version of the agent that reads each field.
    public static func firstVersion(_ field: StatusField) -> VersionTriple {
        switch field {
        case .routerAnswers, .regionKext: return (0, 4, 5)
        case .tunnelGuard, .wifiPower, .wiredNetwork, .tunnelGuardApplied: return (0, 4, 6)
        }
    }

    /// Whether a helper of `version` knows `fix`. Not known (`nil`) or not a version number (a
    /// build of one's own): taken as one that does, as `DNSFollow.helperKnowsFix` always did.
    public static func helperKnows(_ fix: FixID, version: String?) -> Bool {
        guard let version = version, let triple = parse(version) else { return true }
        return triple >= firstVersion(fix)
    }

    /// The first version of the helper that knows each administrative request. The helper decodes
    /// requests strictly, so one it does not know is refused as malformed: the agent sends a
    /// request only to a helper that knows it, as it offers a fix only to one that knows the fix.
    public static func firstVersion(_ request: AdminRequest) -> VersionTriple {
        switch request {
        case .setProtected, .setEnabled, .manualZone, .applyFixes, .restoreAll: return (0, 3, 0)
        case .forgetWiFiNetworks: return (0, 4, 5)
        case .pauseTunnelGuard, .resetBrowserCountry: return (0, 4, 6)
        }
    }

    /// Whether a helper of `version` takes `request` (0.4.6): its kind is known, and so is every
    /// fix it names, since one unknown fix makes the whole `applyFixes` malformed for that helper.
    /// Not known (`nil`) or not a version number: taken as one that does, as `helperKnows` does.
    public static func helperKnowsRequest(_ request: AdminRequest, version: String?) -> Bool {
        if case .applyFixes(let fixes) = request, !fixes.allSatisfy({ helperKnows($0, version: version) }) { return false }
        guard let version = version, let triple = parse(version) else { return true }
        return triple >= firstVersion(request)
    }

    /// Whether an agent that said `version` in its last heartbeat decodes a status that names
    /// `fix`. Every agent knows the fixes of 0.4.4 and before; a newer one only an agent that said
    /// a version at least as new. Not said, or no version: no (it gets the status 0.4.4 knew).
    public static func agentKnows(_ fix: FixID, agentVersion: String?) -> Bool {
        if firstVersion(fix) <= (0, 4, 4) { return true }
        guard let version = agentVersion, let triple = parse(version) else { return false }
        return triple >= firstVersion(fix)
    }

    /// The status the helper gives (0.4.5): to the agent, only what the version it said in its last
    /// heartbeat decodes (`agentKnows`, `agentReads`); to an administrator (`zonecloakd admin
    /// status`, `forAgent` false), everything.
    public static func status(_ status: HelperStatus, routerAnswers: Bool?, agentVersion: String?, forAgent: Bool) -> HelperStatus {
        var out = status
        if forAgent {
            out.fixes = status.fixes.filter { agentKnows($0.key, agentVersion: agentVersion) }
            out.routerAnswers = agentReads(.routerAnswers, agentVersion: agentVersion) ? routerAnswers : nil
            if !agentReads(.regionKext, agentVersion: agentVersion) { out.regionKext = nil }
            if !agentReads(.tunnelGuard, agentVersion: agentVersion) { out.tunnelGuard = nil }
            if !agentReads(.wifiPower, agentVersion: agentVersion) { out.wifiPower = nil }
            if !agentReads(.wiredNetwork, agentVersion: agentVersion) { out.wiredNetwork = nil }
            if !agentReads(.tunnelGuardApplied, agentVersion: agentVersion) { out.tunnelGuardApplied = nil }
        } else {
            out.routerAnswers = routerAnswers
        }
        return out
    }

    /// The fixes an agent's `applyFixes` chooses, with the wanted ones it could not see kept
    /// (0.4.5, review WIRE-1). The agent builds the request from the status it last got, and the
    /// status names only the fixes the version of its last heartbeat decodes (`status`): before
    /// the first heartbeat after the helper started, none of 0.4.5's. A fix that status could not
    /// show was not turned off by the agent's choice, so it stays wanted. The request is kept as it
    /// was asked (order, a name twice: `HelperPolicy.classify` judges it so); the kept fixes follow
    /// it. A fix the agent could see is taken back by leaving it out, as always. Only for the
    /// agent's requests: an administrator's own (`zonecloakd admin set-fixes`) sees every fix.
    public static func keepingUnseen(_ requested: [FixID], wanted: [FixID], agentVersion: String?) -> [FixID] {
        let unseen = wanted.filter { !agentKnows($0, agentVersion: agentVersion) && !requested.contains($0) }
        return requested + unseen
    }

    /// Whether an agent that said `version` in its last heartbeat reads `field`. Not said (`nil`),
    /// or not a version number: no. A field left out costs a line of the window; one the agent
    /// cannot read costs it every status.
    public static func agentReads(_ field: StatusField, agentVersion: String?) -> Bool {
        guard let version = agentVersion, let triple = parse(version) else { return false }
        return triple >= firstVersion(field)
    }

    /// "0.4.5", "0.4.5-dev", "1.2.3-rc.1": the three numbers before any "-"; `nil` otherwise.
    public static func parse(_ version: String) -> VersionTriple? {
        let core = version.split(separator: "-", maxSplits: 1).first.map(String.init) ?? version
        let parts = core.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count >= 3, let major = parts[0], let minor = parts[1], let patch = parts[2] else { return nil }
        return (major, minor, patch)
    }
}
