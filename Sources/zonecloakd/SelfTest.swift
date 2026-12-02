import Darwin
import Foundation
import ZCCore
import ZCMac

/// The read-only self-test (spec v2 §1; review: selftest-unauthenticated-and-root-exec,
/// selftest-and-first-switch-visible). It reads and never writes: SIP, the zones systemsetup lists
/// as root, who answers DNS on this Mac, the Preboot copy against the link, Location Services (as
/// the fix reads them, `Helper.locationServicesReading`) and the automatic time zone, and how the
/// installed agent is signed. It runs nothing from the app bundle or from a path a user can write:
/// /usr/bin/codesign reads the bundle's signature, it does not run the program. Writers and fixes
/// are verified on their first real use. Blocking.
enum SelfTest {
    static func run(pin: String?) -> HelperSelfTest {
        let listing = Runner.run("/usr/sbin/systemsetup", ["-listtimezones"], timeout: 30)
        let listed = listing.succeeded ? SystemsetupParse.listedZones(listing.output) : nil
        let facts = EnvironmentProbe.collect()
        let resolver = ClientIdentity.resolverOwnerIsClient(resolvers: Helper.dnsServers(), listeners: ResolverSockets.listeners())
        let link = RootFiles.linkText(ZoneWriting.localtime)
        let preboot = PrebootState.compare(link: link, preboot: Helper.prebootLinkPath().flatMap(RootFiles.linkText))

        // The agent's signature, as installed.
        let signature = Runner.run("/usr/bin/codesign", ["-dvvv", HelperNames.appBundle], timeout: 30)
        let signing = CodesignParse.facts(signature.output + "\n" + signature.errors)
        let entitlements = Runner.run("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", HelperNames.appBundle], timeout: 30)
        let forbidden = entitlements.succeeded ? CodesignParse.forbidden(entitlementsOutput: Data(entitlements.output.utf8)) : nil
        let readable = signature.succeeded && signing.cdhash != nil

        // Location Services exactly as the fix reads them: the verdict is about what the fix can
        // work with, not a reading of its own.
        return HelperSelfTest(sip: SystemFacts.sip(), listedZones: listed?.count, resolverIsClient: resolver, preboot: preboot,
                              locationServices: Helper.locationServicesReading(),
                              automaticZone: facts.automaticZoneConfirmed ? facts.automaticZone : nil,
                              agentRuntime: readable ? signing.runtime : nil, agentForbiddenEntitlements: forbidden,
                              agentMatchesPin: readable ? (pin.map { $0 == signing.cdhash } ?? false) : nil,
                              at: Date().timeIntervalSince1970)
    }
}
