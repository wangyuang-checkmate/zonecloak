import Darwin
import Foundation
import SystemConfiguration
import ZCCore

/// The Leak Test's readings of 0.4.6 (spec §3): what any app of the user's reads without asking.
/// Read by the agent, as the user, the way the 0.4.6 spike read them on macOS 15, 26 and 27
/// (ci/spike/q1.sh Q4, q2.sh Q10–Q12; Q5 for the browsers): the system's own tools run with the
/// runner of the rest of the probe (`SystemFacts.run`: an empty environment, a time limit) and the
/// browsers' files opened as plain files of the user's (`UserFile`: no link followed, capped).
///
/// Every name read here stays in this process's memory for the moment of the judgement:
/// `EnvironmentFacts` gets counts (`NameLooks.count`), booleans and, for the browsers, the two
/// letters it compares with the VPN location's country, as it does the Wi‑Fi country. Nothing is
/// logged. A reading that fails leaves its fact `nil`, and its line out.
///
/// Blocking (it runs small system tools): call it off the main thread.
public enum EnvironmentProbe046 {
    /// At most this many printers are asked for their description and location.
    static let maxPrinters = 32

    /// Fills the readings the agent makes (the helper's reading has none of them) into facts read
    /// by `EnvironmentProbe.collect()`. Wi‑Fi's power is CoreWLAN's, read with the rest of the
    /// Wi‑Fi in the app (`PlaceSignals`).
    public static func add(to facts: EnvironmentFacts) -> EnvironmentFacts {
        var facts = facts
        let places = NameLooks.places(zones: TimeZone.knownTimeZoneIdentifiers)
        let hints = NameLooks.personHints(fullName: NSFullUserName(), shortName: NSUserName())
        facts.namesPlaceOrPerson = namesPlaceOrPerson(places: places, hints: hints)
        let added = printers(places: places, hints: hints)
        facts.printers = added.count
        facts.printersPlaceOrPerson = added.telling
        facts.userAddedRoots = userAddedRoots()
        // Spike Q13: a plain process browsed Bonjour on all three systems without a prompt, and
        // nothing a user sets changes that; read once there, not again here.
        facts.bonjourBrowsable = true
        facts.chromeCountry = chromeCountry()
        facts.firefoxSearchRegion = firefoxSearchRegion()
        return facts
    }

    // MARK: Router advertisements (Q4)

    /// Whether a physical service whose IPv6 is on learned an IPv6 router or has an IPv6 DNS
    /// server (`Readings046.routerAdvertised`): the dynamic store's State:/Network/Service/<id>/IPv6
    /// (its "InterfaceName" and "Router", kSCPropNetIPv6Router) and …/DNS ("ServerAddresses"), where
    /// the spike found the advertised DNS readable by the user. `nil` when the store cannot be read.
    /// Read by both the agent and the helper (`EnvironmentProbe.collect()`).
    public static func routerAdvertised() -> Bool? {
        guard let store = SCDynamicStoreCreate(nil, "ZoneCloak" as CFString, nil, nil),
              let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv6" as CFString) as? [String] else { return nil }
        var services: [Readings046.IPv6Service] = []
        for key in keys.sorted() {
            guard let ipv6 = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any] else { continue }
            let parts = key.split(separator: "/")
            guard parts.count == 5 else { continue }
            let dns = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(parts[3])/DNS" as CFString) as? [String: Any]
            services.append(Readings046.IPv6Service(
                physical: EnvironmentParse.path(ofInterface: ipv6["InterfaceName"] as? String) == .physical,
                ipv6On: true,
                router: ipv6["Router"] as? String,
                dnsServers: dns?["ServerAddresses"] as? [String] ?? []))
        }
        return Readings046.routerAdvertised(services)
    }

    // MARK: Names (Q10)

    /// How many of the network locations' names, the VPN configurations' names and the automatic
    /// proxy configuration's host look like a place or a person. `nil` when none of the three
    /// could be read.
    static func namesPlaceOrPerson(places: Set<String>, hints: [String]) -> Int? {
        var names: [String] = []
        var read = false
        // The spike read the locations as a plain user with networksetup (Q10 inListAsUser).
        let locations = SystemFacts.run("/usr/sbin/networksetup", ["-listlocations"], timeout: 10)
        if locations.status == 0 {
            read = true
            names += Readings046.lines(locations.output)
        }
        let configurations = SystemFacts.run("/usr/sbin/scutil", ["--nc", "list"], timeout: 10)
        if configurations.status == 0 {
            read = true
            names += Readings046.vpnConfigurationNames(scutilNCList: configurations.output)
        }
        if let settings = EnvironmentProbe.proxySettings() {
            read = true
            if let host = Readings046.pacHost(settings.scriptURL) { names.append(host) }
        }
        guard read else { return nil }
        return NameLooks.count(names, places: places, personHints: hints)
    }

    // MARK: Printers (Q11)

    /// How many printers are added to this Mac, and how many of them have a queue name, a
    /// description or a location that looks like a place or a person. Only the queues added here
    /// (`lpstat -p`), each asked of the local scheduler (`lpoptions -p`); never the printers the
    /// network announces, which asking about could reach. `nil` and `nil` when the list cannot be
    /// read.
    static func printers(places: Set<String>, hints: [String]) -> (count: Int?, telling: Int?) {
        let listed = SystemFacts.run("/usr/bin/lpstat", ["-p"], timeout: 10)
        let queues = Readings046.printerQueues(lpstatP: listed.output)
        if queues.isEmpty {
            // No printer: lpstat says so (and exits with an error [需核实]); anything else is unread.
            if listed.status == 0 || Readings046.noPrinters(lpstatP: listed.output) { return (count: 0, telling: 0) }
            return (count: nil, telling: nil)
        }
        var telling = 0
        for queue in queues.prefix(maxPrinters) {
            // The name was checked (`Readings046.isPrinterQueue`): it never reads as an option.
            let options = SystemFacts.run("/usr/bin/lpoptions", ["-p", queue], timeout: 10)
            let texts = options.status == 0 ? Readings046.printerTexts(lpoptions: options.output) : []
            if NameLooks.count([queue] + texts, places: places, personHints: hints) > 0 { telling += 1 }
        }
        return (queues.count, telling)
    }

    // MARK: Root certificates (Q12)

    /// How many certificates the user's and the administrators' trust settings hold (`security
    /// dump-trust-settings` and `-d`, as the spike counted them): the system's own are in neither.
    static func userAddedRoots() -> Int? {
        let user = SystemFacts.run("/usr/bin/security", ["dump-trust-settings"], timeout: 30)
        let admin = SystemFacts.run("/usr/bin/security", ["dump-trust-settings", "-d"], timeout: 30)
        return Readings046.addedRoots(user: Readings046.trustedCertificates(dumpTrustSettings: user.output, status: user.status),
                                      admin: Readings046.trustedCertificates(dumpTrustSettings: admin.output, status: admin.status))
    }

    // MARK: Browsers (Q5)

    /// The country Chrome remembers in this user's Local State (`BrowserPrefs.rememberedCountry`);
    /// `nil` without one, or when the file is not a regular file of the user's within the cap.
    static func chromeCountry() -> String? {
        guard case .read(let bytes, _) = UserFile.read(NSHomeDirectory() + "/" + BrowserPrefs.localStatePath,
                                                       maxBytes: BrowserPrefs.maxLocalStateBytes),
              let values = BrowserPrefs.chromeCountry(localState: bytes) else { return nil }
        return BrowserPrefs.rememberedCountry(values)
    }

    /// Firefox's folder in the user's Application Support, and how large its profiles.ini may be.
    static let firefoxFolder = "Library/Application Support/Firefox"
    static let maxProfilesINIBytes = 256 * 1024

    /// Firefox's search region in its default profile's prefs.js (the profile profiles.ini names,
    /// `Readings046.firefoxProfile`); `nil` when it is not there, as the spike found it on every
    /// runner. Only read, never written.
    static func firefoxSearchRegion() -> String? {
        let folder = NSHomeDirectory() + "/" + firefoxFolder
        guard case .read(let ini, _) = UserFile.read(folder + "/profiles.ini", maxBytes: maxProfilesINIBytes),
              let profile = Readings046.firefoxProfile(profilesINI: String(decoding: ini, as: UTF8.self)),
              case .read(let prefs, _) = UserFile.read(folder + "/" + profile + "/prefs.js", maxBytes: BrowserPrefs.maxPrefsBytes) else {
            return nil
        }
        return BrowserPrefs.firefoxSearchRegion(prefsJS: prefs)
    }
}
