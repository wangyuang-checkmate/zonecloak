import Foundation

// The Leak Test's lines of what the local network shows (0.4.5, workstream B): what DHCP handed
// out, judged (`LocalNetwork.exposure`); whether the Wi‑Fi network sees the hardware address;
// whether the router tells any app the public address. Each says the conclusion, never a value.

extension EnvironmentCheck {
    typealias LineMaker = (String, EnvironmentVerdict, StringKey, StringKey?) -> EnvironmentLine

    /// The DHCP line when it can be judged (0.4.5): the lease kept by hand first, then what the
    /// network handed out. `nil` leaves the line to 0.4.4's reading (`dhcpNamesISP`).
    static func lanDHCP(_ facts: EnvironmentFacts, line: LineMaker) -> EnvironmentLine? {
        if facts.localDetailsHidden == true {
            return facts.pinnedDNSFromNetwork == true ? line("dhcp", .attention, .envDHCPPinnedNetworkDNS, .envAdviceDNSFollowOn)
                                                      : line("dhcp", .good, .envDHCPPinned, nil)
        }
        switch facts.dhcpExposure {
        case .routerOnly?: return line("dhcp", .good, .envDHCPRouterOnly, nil)
        case .details?: return line("dhcp", .attention, .envDHCPDetails, .envAdviceDHCPDetails)
        case nil: return nil
        }
    }

    /// The Wi‑Fi address and the router's answer (`lanIDs`); no line where nothing was read.
    static func lanLines(_ facts: EnvironmentFacts, line: LineMaker) -> [EnvironmentLine] {
        var lines: [EnvironmentLine] = []
        switch facts.wifiHardwareAddress {
        case true?: lines.append(line("wifiAddress", .attention, .envWiFiHardwareAddress, .envAdviceWiFiAddress))
        case false?: lines.append(line("wifiAddress", .good, .envWiFiPrivateAddress, nil))
        case nil: break
        }
        if facts.routerQueriesBlocked == true {
            lines.append(line("routerPublic", .good, .envRouterPublicBlocked, nil))
        } else {
            switch facts.routerAnswersPublicAddress {
            case true?: lines.append(line("routerPublic", .attention, .envRouterPublicAnswers, .envAdviceRouterPublic))
            case false?: lines.append(line("routerPublic", .good, .envRouterPublicQuiet, nil))
            case nil: break
            }
        }
        return lines
    }

    /// The country countryd's cache names (`/private/var/db/com.apple.countryd/countryCodeCache.plist`,
    /// 0444: any app reads it; 0.4.5 spike P6), from the property list as read: the first two-letter
    /// string under a key that names a country, keys in order, nested dictionaries and arrays
    /// included. `nil` when none: the line is left out. [unverified: the cache's keys; z3 records
    /// their names and kinds, never a value]
    public static func estimatedCountry(cache: Any) -> String? {
        func walk(_ value: Any, countryKey: Bool) -> String? {
            if let text = value as? String {
                let code = text.trimmingCharacters(in: .whitespaces).uppercased()
                return countryKey && FixPlan.countryCode(code) != nil ? code : nil
            }
            if let dictionary = value as? [String: Any] {
                for key in dictionary.keys.sorted() {
                    if let found = walk(dictionary[key]!, countryKey: countryKey || key.lowercased().contains("countr")) { return found }
                }
            }
            if let array = value as? [Any] {
                for item in array { if let found = walk(item, countryKey: countryKey) { return found } }
            }
            return nil
        }
        return walk(cache, countryKey: false)
    }

    static func lanTitleKey(_ text: StringKey) -> StringKey? {
        switch text {
        case .envDHCPRouterOnly: return .ltDHCPRouterOnly
        case .envDHCPDetails: return .ltDHCPDetails
        case .envDHCPPinned: return .ltDHCPPinned
        case .envDHCPPinnedNetworkDNS: return .ltDHCPPinnedNetworkDNS
        case .envWiFiHardwareAddress: return .ltWiFiHardwareAddress
        case .envWiFiPrivateAddress: return .ltWiFiPrivateAddress
        case .envRouterPublicAnswers: return .ltRouterPublicAnswers
        case .envRouterPublicBlocked: return .ltRouterPublicBlocked
        case .envRouterPublicQuiet: return .ltRouterPublicQuiet
        case .envEstimatedCountrySame: return .ltEstimatedCountrySame
        case .envEstimatedCountryOther: return .ltEstimatedCountryOther
        case .envEstimatedCountryNoExit: return .ltEstimatedCountryNoExit
        default: return names046TitleKey(text)
        }
    }

    /// The helper's part of the facts (0.4.5): which of its fixes are in effect, and the router's
    /// answer it gave in its status. Words only. Without a status, the facts as they were.
    public static func addHelper(_ status: HelperStatus?, to facts: EnvironmentFacts) -> EnvironmentFacts {
        guard let status = status else { return facts }
        var facts = facts
        facts.localDetailsHidden = status.fixes[.localNetworkDetailsHidden] == .applied
        facts.routerQueriesBlocked = status.fixes[.routerAddressQueriesBlocked] == .applied
        if let answers = status.routerAnswers { facts.routerAnswersPublicAddress = answers }
        if facts.localDetailsHidden != true { facts.pinnedDNSFromNetwork = nil }
        // 0.4.6: whether the IPv6 fix keeps the advertised DNS from being read (`raDNS`).
        facts.ipv6OffApplied = status.fixes[.ipv6OffOnPhysical] == .applied
        return facts
    }
}
