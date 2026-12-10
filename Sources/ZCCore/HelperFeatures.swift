import Foundation

// Which helper knows what (0.4.5): the one version gate for fixes and requests a later helper
// added. The helper decodes the status, the requests and the fixes strictly (an unknown fix, status
// or request is an error), so the agent offers a fix, and sends a request, only to a helper of a
// version that knows it. The helper is installed and updated with the app it came in: the version
// the agent reads of the installed bundle is the helper's as far as the agent can tell. A helper an
// update rolled back refuses what it does not know, and the window says the request was refused.

/// A fix or a request a helper has only from some version on.
public enum HelperFeature: String, CaseIterable, Sendable {
    /// `FixID.systemDNSFollowsVPN` (0.4.4).
    case systemDNSFollowsVPN
    /// `FixID.deviceRegionFollowsExit` (0.4.5): the region the Mac reports, by a kernel extension.
    case deviceRegionFollowsExit
    /// `HelperRequest.listSavedWiFi` (0.4.5).
    case listSavedWiFi
    /// `AdminRequest.forgetWiFiNetworks` (0.4.5).
    case forgetWiFiNetworks

    /// The first helper version that knows it.
    public var firstVersion: (Int, Int, Int) {
        switch self {
        case .systemDNSFollowsVPN: return FixVersions.firstVersion(.systemDNSFollowsVPN)
        case .deviceRegionFollowsExit: return FixVersions.firstVersion(.deviceRegionFollowsExit)
        case .listSavedWiFi, .forgetWiFiNetworks: return (0, 4, 5)
        }
    }

    /// The feature a fix is, for the fixes that came after 0.4.3; `nil` for those every helper of
    /// 0.3.0 on knows.
    public static func of(_ fix: FixID) -> HelperFeature? {
        switch fix {
        case .systemDNSFollowsVPN: return .systemDNSFollowsVPN
        case .deviceRegionFollowsExit: return .deviceRegionFollowsExit
        case .locationServicesOff, .automaticZoneOff, .cityKeysRemoved, .ipv6OffOnPhysical, .genericComputerName, .regionFollowsExit,
             .ipconfigVerboseOff, .localNetworkDetailsHidden, .routerAddressQueriesBlocked, .neutralTimeServer, .tunnelOutsideBlocked,
             .wifiOffWhileProtected, .browserWebRTCPolicy:
            // The fixes `FixVersions` alone gates (`helperKnows(fix:version:)` asks it).
            return nil
        }
    }
}

public enum HelperVersionGate {
    /// "0.4.5", "0.4.5-dev", "1.2.3-rc.1" as (major, minor, patch); `nil` for anything else.
    public static func parse(_ version: String) -> (Int, Int, Int)? { FixVersions.parse(version) }

    /// Whether a helper of this version knows the feature. Not known (`nil`) or not a version
    /// number (a build of one's own): taken as one that does, as 0.4.4 did for its DNS fix.
    /// A "-dev" build of a version counts as that version: it is built from the same source.
    public static func helperKnows(_ feature: HelperFeature, version: String?) -> Bool {
        guard let version = version, let parsed = parse(version) else { return true }
        return parsed >= feature.firstVersion
    }

    /// Whether a helper of this version knows the fix: every fix from before 0.4.4 always.
    public static func helperKnows(fix: FixID, version: String?) -> Bool {
        FixVersions.helperKnows(fix, version: version)
    }
}
