import Foundation

// 0.4.6 workstream H: what the root helper's readings for the new fixes mean. The helper runs the
// tools (`defaults`, `networksetup`, the dynamic store, `sudo -H -u <owner> defaults export`) and
// hands their answers here; nothing here runs anything, and nothing prints a value (a name, an
// interface, an address, a domain's content).

public enum HelperExec046 {

    // MARK: `defaults read <file> <key>`

    /// One string key as `defaults read <file> <key>` printed it: `.text` (without the one newline
    /// the tool adds), `.absent` when the key or the whole domain does not exist (the tool says so
    /// on standard error), `nil` for anything else (an error, a tool that did not start, a value
    /// that is no string: `defaults` prints a dictionary or an array between braces or brackets).
    public static func defaultsString(status: Int32, output: String, errors: String) -> FixValue? {
        if status == 0 {
            var text = output
            if text.hasSuffix("\n") { text.removeLast() }
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("(") && trimmed.hasSuffix(")")) { return nil }
            return .text(text)
        }
        guard status > 0, errors.contains("does not exist") else { return nil }
        return .absent
    }

    /// The SMB server's names from the two keys' readings (`defaultsString`); `nil` unless both
    /// read: a half-read pair would record one original and lose the other.
    public static func smbNames(netBIOSName: FixValue?, serverDescription: FixValue?) -> FixFacts.SMBNames? {
        func text(_ value: FixValue?) -> String?? {
            switch value {
            case .text(let name)?: return .some(name)
            case .absent?: return .some(nil)
            default: return nil
            }
        }
        guard let netBIOS = text(netBIOSName), let description = text(serverDescription) else { return nil }
        return FixFacts.SMBNames(netBIOSName: netBIOS, serverDescription: description)
    }

    // MARK: Wi-Fi off

    /// One enabled network service as the helper read it for the wired uplink (`FixFacts.wiredUplink`).
    public struct UplinkService: Equatable, Sendable, CustomReflectable {
        public var device: String
        /// On a physical interface (Ethernet or Wi-Fi; not a tunnel, a bridge or a phone's tether).
        public var physical: Bool
        /// One of the Wi-Fi interfaces `networksetup -listallhardwareports` lists.
        public var wifi: Bool
        /// The IPv4 addresses its state holds now.
        public var ipv4Addresses: Int
        /// Its IPv4 state names a router: the default route can go through it.
        public var router: Bool

        public init(device: String, physical: Bool, wifi: Bool, ipv4Addresses: Int, router: Bool) {
            self.device = device
            self.physical = physical
            self.wifi = wifi
            self.ipv4Addresses = ipv4Addresses
            self.router = router
        }

        public var customMirror: Mirror { Mirror(self, children: []) }
    }

    /// Whether a wired (not Wi-Fi) physical service has an IPv4 address and a router now: with
    /// Wi-Fi off, the default route goes through it. `nil` when the services were not read.
    public static func wiredUplink(_ services: [UplinkService]?) -> Bool? {
        guard let services = services else { return nil }
        return services.contains { $0.physical && !$0.wifi && $0.ipv4Addresses > 0 && $0.router }
    }

    /// Each Wi-Fi interface and its power: the interfaces `networksetup -listallhardwareports`
    /// lists (`WiFiPower.interfaces`), each with what `power` (`networksetup -getairportpower <if>`)
    /// printed. An interface whose power does not read is left out (`FixFacts.wifiPower`). `nil`
    /// when the hardware ports could not be listed.
    public static func wifiPower(hardwarePorts: String?, power: (String) -> String?) -> [String: Bool]? {
        guard let ports = hardwarePorts else { return nil }
        var out: [String: Bool] = [:]
        for interface in WiFiPower.interfaces(hardwarePorts: ports) {
            guard let output = power(interface), let on = WiFiPower.power(airportPower: output) else { continue }
            out[interface] = on
        }
        return out
    }

    // MARK: Router advertisements

    /// Whether a physical service has a router advertisement as the dynamic store shows it
    /// (`FixFacts.NetworkService.ipv6RouterAdvertised`): an IPv6 router in its IPv6 state (a
    /// default router with a lifetime above 0), or an IPv6 DNS server in its DNS state (RDNSS,
    /// or DHCPv6 that an advertisement started). `nil` when the store could not be read.
    /// [需核实: that `State:/Network/Service/<id>/IPv6` holds "Router" for an advertised router and
    /// drops it at lifetime 0 on 15, 26 and 27; the 0.4.6 spike saw the advertised DNS in the
    /// service's DNS state]
    public static func routerAdvertised(storeRead: Bool, ipv6Router: String?, dnsServers: [String]?) -> Bool? {
        guard storeRead else { return nil }
        if let router = ipv6Router.flatMap(resolverAddress), router.family == .ipv6, !router.bytes.allSatisfy({ $0 == 0 }) { return true }
        return (dnsServers ?? []).contains { resolverAddress($0)?.family == .ipv6 }
    }

    // MARK: The tunnel guard

    /// An address as the system writes a resolver or a router ("fe80::1%en0"): without its scope.
    /// `nil` for anything that is no numeric address.
    public static func resolverAddress(_ text: String) -> IPAddress? {
        let bare = text.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? text
        return IPAddress(bare)
    }

    /// Each physical interface with its routers, for `TunnelGuard.nodes`: every service's device
    /// with the routers of its IPv4 and IPv6 state. A device whose name the rules could not hold is
    /// left out; one without a router that reads is there with none.
    public static func routers(_ services: [(device: String, router: String?)]) -> [String: Set<IPAddress>] {
        var out: [String: Set<IPAddress>] = [:]
        for (device, router) in services where RouterBlock.isInterfaceName(device) {
            var known = out[device] ?? []
            if let address = router.flatMap(resolverAddress) { known.insert(address) }
            out[device] = known
        }
        return out
    }

    // MARK: The undo list

    /// The undo list's text (`UndoList.render`), `nil` when it has no line: the file is then
    /// removed, so that an uninstaller without the helper finds nothing to act on.
    public static func undoText(originals: HelperOriginals, generic: String?, owner: Int?) -> String? {
        let text = UndoList.render(originals: originals, generic: generic, owner: owner)
        return text == UndoList.header + "\n" ? nil : text
    }

    // MARK: Browser policies

    /// `sudo` arguments that print one of the fix's domains of the owner's preferences as an XML
    /// property list (`defaults export <domain> -`), with HOME set to the owner's (`-H`). `nil`
    /// for an owner that is no plain account name, and for a domain the fix does not write.
    /// [需核实: what `defaults export` prints for a domain that does not exist yet]
    public static func exportArguments(domain: String, owner: String) -> [String]? {
        guard BrowserPolicy.isAccountName(owner), BrowserPolicy.knownKeys.contains(where: { $0.domain == domain }) else { return nil }
        return ["-H", "-u", owner, "/usr/bin/defaults", "export", domain, "-"]
    }

    /// The values of the keys the fix reads (`BrowserPolicy.keysToRead`), from each domain as read
    /// (`nil`: the domain could not be read, and its keys are not listed: the plan says unreadable).
    public static func policyValues(domains: [String: [String: PlistValue]?]) -> [BrowserPolicy.Key: FixValue] {
        var out: [BrowserPolicy.Key: FixValue] = [:]
        for key in BrowserPolicy.keysToRead {
            guard let read = domains[key.domain], let entries = read else { continue }
            out[key] = entries[key.key].map(FixValue.plist) ?? .absent
        }
        return out
    }

    // MARK: The browser-prefs subcommand

    /// `sudo` arguments that run the app's hidden subcommand (`BrowserPrefsAction`) as the owner,
    /// with HOME set to the owner's (`-H`): it edits a file of the user's, as the user. `nil` for
    /// an owner that is no plain account name (root among them).
    public static func browserPrefsArguments(action: BrowserPrefsAction, owner: String) -> [String]? {
        guard BrowserPolicy.isAccountName(owner) else { return nil }
        return ["-H", "-u", owner, HelperNames.appExecutable] + action.arguments
    }

    /// The subcommand's answer as it printed it (with or without one newline after it); `nil` for
    /// anything else, or more than `BrowserPrefs.maxResponseBytes`.
    public static func browserPrefsResponse(output: String) -> BrowserPrefsResponse? {
        var bytes = Array(output.utf8)
        guard bytes.count <= BrowserPrefs.maxResponseBytes + 1 else { return nil }
        if bytes.last == UInt8(ascii: "\n") { bytes.removeLast() }
        return BrowserPrefsResponse(decoding: bytes)
    }

    /// Whether Chrome runs as the owner (`BrowserPrefs.chromeRunning` over the paths of the
    /// owner's processes only: another user's Chrome writes another Local State). `nil` when the
    /// process table could not be read. A process that is gone by now, or a zombie (`gone`: its
    /// path cannot be read because it runs nothing), is left out: one that vanished between the
    /// table and its path must never block the reset or its restore, as the app's own
    /// `browser-prefs` leaves it out.
    public static func chromeRunning(processes: [(uid: UInt32, path: String?, gone: Bool)]?, owner: UInt32) -> Bool? {
        guard let processes = processes else { return nil }
        return BrowserPrefs.chromeRunning(processPaths: processes.filter { $0.uid == owner && !$0.gone }.map(\.path))
    }
}

extension HelperFixes {
    /// The SMB server's names of a Mac updated from 0.4.5 (0.4.6, reviewer's note on §2.4): 0.4.5
    /// changed the computer name and the local host name, netbiosd followed with names derived
    /// from the generic one, and the SMB keys' originals were lost then. With a name of the fix's
    /// on record and no SMB original, the keys are recorded as they read now, except a value that
    /// counts as ours (`FixPlan.isSMBOurs`), which is recorded as absent: the restore then removes
    /// it after the names, and netbiosd derives the key from the restored name [需核实: that
    /// netbiosd fills a removed key from the computer name]. Not readable, or held by a later
    /// version's item: nothing. Returns whether the record changed (it is then saved).
    public static func keepSMBOriginalsAfterUpdate(_ facts: FixFacts, in originals: inout HelperOriginals, at now: Timestamp) -> Bool {
        guard originals.computerName != nil || originals.localHostName != nil, let smb = facts.smbNames else { return false }
        let generic = FixPlan.genericName(modelFamily: facts.modelFamily)
        func original(_ value: String?) -> String? {
            guard let value = value, !FixPlan.isSMBOurs(value, generic: generic) else { return nil }
            return value
        }
        var recorded = false
        if originals.unknownItems["smbNetBIOSName"] == nil {
            recorded = originals.keep(\.smbNetBIOSName, original(smb.netBIOSName), at: now) || recorded
        }
        if originals.unknownItems["smbServerDescription"] == nil {
            recorded = originals.keep(\.smbServerDescription, original(smb.serverDescription), at: now) || recorded
        }
        return recorded
    }
}
