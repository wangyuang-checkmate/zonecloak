// ZCPrefs: the SystemConfiguration preference writes 0.4.5 would make, done the way the helper
// would do them (SCPreferences, then commit and apply), for the P2 and P3 experiments.
//
//   zcprefs get PREFS_ID KEY                       prints the value's JSON-ish description or "(none)"
//   zcprefs setbool PREFS_ID KEY true|false
//   zcprefs remove PREFS_ID KEY
//   zcprefs dns-show SERVICE_ID                    DomainName and SearchDomains of Setup: DNS ("(none)")
//   zcprefs dns-set SERVICE_ID DOMAIN              DomainName = DOMAIN, SearchDomains = [DOMAIN]
//   zcprefs dns-clear SERVICE_ID                   removes both keys (and the DNS entity if it is empty)
//
// Exit 0 on success, 1 on a failed call, 2 on bad usage.
import Foundation
import SystemConfiguration

func fail(_ text: String) -> Never {
    FileHandle.standardError.write((text + "\n").data(using: .utf8)!)
    exit(1)
}

let args = CommandLine.arguments
guard args.count >= 3 else { fail("usage") }

func open(_ id: String?) -> SCPreferences {
    guard let prefs = SCPreferencesCreate(nil, "ZCPrefs" as CFString, id as CFString?) else {
        fail("SCPreferencesCreate failed: \(SCErrorString(SCError()))")
    }
    return prefs
}

func save(_ prefs: SCPreferences) {
    guard SCPreferencesCommitChanges(prefs) else { fail("commit failed: \(SCErrorString(SCError()))") }
    guard SCPreferencesApplyChanges(prefs) else { fail("apply failed: \(SCErrorString(SCError()))") }
}

func lock(_ prefs: SCPreferences) {
    guard SCPreferencesLock(prefs, true) else { fail("lock failed: \(SCErrorString(SCError()))") }
}

func dnsPath(_ service: String) -> CFString { "/\(kSCPrefNetworkServices)/\(service)/\(kSCEntNetDNS)" as CFString }

switch args[1] {
case "get":
    guard args.count == 4 else { exit(2) }
    let prefs = open(args[2])
    if let value = SCPreferencesGetValue(prefs, args[3] as CFString) { print(value) } else { print("(none)") }
case "setbool":
    guard args.count == 5 else { exit(2) }
    let prefs = open(args[2])
    lock(prefs)
    guard SCPreferencesSetValue(prefs, args[3] as CFString, (args[4] == "true") as CFBoolean) else { fail("set failed") }
    save(prefs)
    SCPreferencesUnlock(prefs)
case "remove":
    guard args.count == 4 else { exit(2) }
    let prefs = open(args[2])
    lock(prefs)
    _ = SCPreferencesRemoveValue(prefs, args[3] as CFString)
    save(prefs)
    SCPreferencesUnlock(prefs)
case "dns-show":
    let prefs = open(nil)
    let dns = SCPreferencesPathGetValue(prefs, dnsPath(args[2])) as? [String: Any]
    print("DomainName=\(dns?[kSCPropNetDNSDomainName as String] ?? "(none)")")
    print("SearchDomains=\(dns?[kSCPropNetDNSSearchDomains as String] ?? "(none)")")
    print("keys=\((dns?.keys.sorted() ?? []).joined(separator: ","))")
case "dns-set":
    guard args.count == 4 else { exit(2) }
    let prefs = open(nil)
    lock(prefs)
    var dns = (SCPreferencesPathGetValue(prefs, dnsPath(args[2])) as? [String: Any]) ?? [:]
    dns[kSCPropNetDNSDomainName as String] = args[3]
    dns[kSCPropNetDNSSearchDomains as String] = [args[3]]
    guard SCPreferencesPathSetValue(prefs, dnsPath(args[2]), dns as CFDictionary) else { fail("path set failed: \(SCErrorString(SCError()))") }
    save(prefs)
    SCPreferencesUnlock(prefs)
case "dns-clear":
    let prefs = open(nil)
    lock(prefs)
    var dns = (SCPreferencesPathGetValue(prefs, dnsPath(args[2])) as? [String: Any]) ?? [:]
    dns.removeValue(forKey: kSCPropNetDNSDomainName as String)
    dns.removeValue(forKey: kSCPropNetDNSSearchDomains as String)
    if dns.isEmpty {
        _ = SCPreferencesPathRemoveValue(prefs, dnsPath(args[2]))
    } else {
        guard SCPreferencesPathSetValue(prefs, dnsPath(args[2]), dns as CFDictionary) else { fail("path set failed") }
    }
    save(prefs)
    SCPreferencesUnlock(prefs)
default:
    exit(2)
}
