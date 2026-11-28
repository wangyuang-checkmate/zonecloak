import XCTest
@testable import ZCCore

final class AdaptersTests: XCTestCase {

    // Everything the tool may write is spelled out here once more, independently of the code under test.
    private let chrome = "com.google.Chrome"
    private let edge = "com.microsoft.edgemac"
    private let firefox = "org.mozilla.firefox"

    private let chromeWebRTC = OwnedTarget.preference(domain: "com.google.Chrome", key: "WebRtcIPHandling", subkey: nil)
    private let chromeLocation = OwnedTarget.preference(domain: "com.google.Chrome", key: "DefaultGeolocationSetting", subkey: nil)
    private let edgeWebRTC = OwnedTarget.preference(domain: "com.microsoft.Edge", key: "WebRtcLocalhostIpHandling", subkey: nil)
    private let edgeLocation = OwnedTarget.preference(domain: "com.microsoft.Edge", key: "DefaultGeolocationSetting", subkey: nil)
    private let firefoxSwitch = OwnedTarget.preference(domain: "org.mozilla.firefox", key: "EnterprisePoliciesEnabled", subkey: nil)
    private let firefoxAddressOnly = OwnedTarget.preference(domain: "org.mozilla.firefox", key: "Preferences",
                                                            subkey: "media.peerconnection.ice.default_address_only")
    private let firefoxNoHost = OwnedTarget.preference(domain: "org.mozilla.firefox", key: "Preferences",
                                                       subkey: "media.peerconnection.ice.no_host")
    private let firefoxProxyOnly = OwnedTarget.preference(domain: "org.mozilla.firefox", key: "Preferences",
                                                          subkey: "media.peerconnection.ice.proxy_only_if_behind_proxy")
    private let firefoxLocation = OwnedTarget.preference(domain: "org.mozilla.firefox", key: "Permissions", subkey: "Location")

    private let strict = PlistValue.string("disable_non_proxied_udp")
    private let tun = PlistValue.string("default_public_interface_only")
    private let two = PlistValue.int(2)
    private let yes = PlistValue.bool(true)
    private let locked = PlistValue.dict(["Value": .bool(true), "Status": .string("locked")])
    private let noLocation = PlistValue.dict(["BlockNewRequests": .bool(true), "Locked": .bool(true)])

    /// Hardening with everything on: strict WebRTC and the geolocation block.
    private let everything = HardeningOptions(webrtc: .strict, blockGeolocation: true)

    private func input(_ options: [BundleID: HardeningOptions], off: Set<PolicyKey> = [],
                       layers: FirefoxPolicyLayers = FirefoxPolicyLayers()) -> HardeningInput {
        HardeningInput(options: options, gates: PolicyGates(off: off), firefoxLayers: layers)
    }

    private func desired(_ options: [BundleID: HardeningOptions], off: Set<PolicyKey> = [],
                         layers: FirefoxPolicyLayers = FirefoxPolicyLayers()) -> [OwnedTarget: PlistValue] {
        Adapters.desired(for: input(options, off: off, layers: layers))
    }

    /// Hardening off, and every combination of mode and geolocation block.
    private var choices: [HardeningOptions?] {
        var out: [HardeningOptions?] = [nil]
        for mode in WebRTCMode.allCases {
            for block in [false, true] { out.append(HardeningOptions(webrtc: mode, blockGeolocation: block)) }
        }
        return out
    }

    /// Every combination of choices for the three browsers.
    private var everyChoice: [[BundleID: HardeningOptions]] {
        var out: [[BundleID: HardeningOptions]] = []
        for forChrome in choices {
            for forEdge in choices {
                for forFirefox in choices {
                    var options: [BundleID: HardeningOptions] = [:]
                    options[chrome] = forChrome
                    options[edge] = forEdge
                    options[firefox] = forFirefox
                    out.append(options)
                }
            }
        }
        return out
    }

    /// A tiny outside world: preference domains as nested property lists, read and changed the
    /// way the platform layer has to do it for a target with and without a sub-key.
    private final class Outside {
        var domains: [String: [String: PlistValue]] = [:]
        /// Writes that would have replaced a value the planner never saw.
        var violations = 0

        func read(_ target: OwnedTarget) -> PlistValue? {
            guard case .preference(let domain, let key, let subkey) = target, let value = domains[domain]?[key] else { return nil }
            guard let subkey = subkey else { return value }
            // A key that should be a dictionary but holds something else is reported as it is,
            // so the planner sees a foreign value instead of an empty slot.
            guard case .dict(let entries) = value else { return value }
            return entries[subkey]
        }

        func write(_ target: OwnedTarget, _ value: PlistValue?) {
            guard case .preference(let domain, let key, let subkey) = target else { return }
            var top = domains[domain] ?? [:]
            if let subkey = subkey {
                var entries: [String: PlistValue] = [:]
                if let existing = top[key] {
                    if case .dict(let found) = existing { entries = found } else { violations += 1 }
                }
                entries[subkey] = value
                // A dictionary goes away with its last entry: nothing empty is left behind.
                top[key] = entries.isEmpty ? nil : .dict(entries)
            } else {
                top[key] = value
            }
            domains[domain] = top.isEmpty ? nil : top
        }

        func apply(_ plan: ManifestPlan, to manifest: inout Manifest) {
            manifest.record(plan.record)          // journal first
            for op in plan.ops {
                switch op {
                case .write(let target, let value): write(target, value)
                case .restore(let target, let prior): write(target, prior)
                }
            }
            manifest.forget(plan.forget)
        }
    }

    /// One reconciliation: plan against the adapter's desired state and carry the plan out.
    @discardableResult
    private func reconcile(_ outside: Outside, _ manifest: inout Manifest, _ input: HardeningInput, now: Timestamp = 10) -> ManifestPlan {
        let plan = manifest.plan(desired: Adapters.desired(for: input), current: outside.read, now: now)
        outside.apply(plan, to: &manifest)
        return plan
    }

    // MARK: Payloads

    func testChromePayloads() {
        XCTAssertEqual(desired([chrome: HardeningOptions(webrtc: .strict)]), [chromeWebRTC: strict])
        XCTAssertEqual(desired([chrome: HardeningOptions(webrtc: .tun)]), [chromeWebRTC: tun])
        XCTAssertEqual(desired([chrome: HardeningOptions(webrtc: .off)]), [:])
        XCTAssertEqual(desired([chrome: HardeningOptions(webrtc: .strict, blockGeolocation: true)]), [chromeWebRTC: strict, chromeLocation: two])
        XCTAssertEqual(desired([chrome: HardeningOptions(webrtc: .tun, blockGeolocation: true)]), [chromeWebRTC: tun, chromeLocation: two])
        XCTAssertEqual(desired([chrome: HardeningOptions(webrtc: .off, blockGeolocation: true)]), [chromeLocation: two])
    }

    func testEdgePayloadsGoIntoItsOwnDomainUnderItsOwnKey() {
        XCTAssertEqual(desired([edge: HardeningOptions(webrtc: .strict)]), [edgeWebRTC: strict])
        XCTAssertEqual(desired([edge: HardeningOptions(webrtc: .tun)]), [edgeWebRTC: tun])
        XCTAssertEqual(desired([edge: HardeningOptions(webrtc: .off)]), [:])
        XCTAssertEqual(desired([edge: HardeningOptions(webrtc: .strict, blockGeolocation: true)]), [edgeWebRTC: strict, edgeLocation: two])
        XCTAssertEqual(desired([edge: HardeningOptions(webrtc: .tun, blockGeolocation: true)]), [edgeWebRTC: tun, edgeLocation: two])
        XCTAssertEqual(desired([edge: HardeningOptions(webrtc: .off, blockGeolocation: true)]), [edgeLocation: two])
    }

    func testFirefoxPayloads() {
        XCTAssertEqual(desired([firefox: HardeningOptions(webrtc: .strict)]),
                       [firefoxSwitch: yes, firefoxAddressOnly: locked, firefoxNoHost: locked, firefoxProxyOnly: locked])
        XCTAssertEqual(desired([firefox: HardeningOptions(webrtc: .tun)]),
                       [firefoxSwitch: yes, firefoxAddressOnly: locked, firefoxNoHost: locked])
        XCTAssertEqual(desired([firefox: HardeningOptions(webrtc: .off)]), [:])
        XCTAssertEqual(desired([firefox: HardeningOptions(webrtc: .strict, blockGeolocation: true)]),
                       [firefoxSwitch: yes, firefoxAddressOnly: locked, firefoxNoHost: locked, firefoxProxyOnly: locked, firefoxLocation: noLocation])
        XCTAssertEqual(desired([firefox: HardeningOptions(webrtc: .tun, blockGeolocation: true)]),
                       [firefoxSwitch: yes, firefoxAddressOnly: locked, firefoxNoHost: locked, firefoxLocation: noLocation])
        XCTAssertEqual(desired([firefox: HardeningOptions(webrtc: .off, blockGeolocation: true)]),
                       [firefoxSwitch: yes, firefoxLocation: noLocation])
    }

    func testSwitchingHardeningOnMeansStrictWithoutTheGeolocationBlock() {
        XCTAssertEqual(HardeningOptions(), HardeningOptions(webrtc: .strict, blockGeolocation: false))
        XCTAssertEqual(desired([chrome: HardeningOptions(), edge: HardeningOptions(), firefox: HardeningOptions()]), [
            chromeWebRTC: strict, edgeWebRTC: strict,
            firefoxSwitch: yes, firefoxAddressOnly: locked, firefoxNoHost: locked, firefoxProxyOnly: locked,
        ])
    }

    func testTheResultIsTheUnionOverTheBrowsersThatAreSwitchedOn() {
        let forChrome = HardeningOptions()
        let forEdge = HardeningOptions(webrtc: .tun, blockGeolocation: true)
        let forFirefox = HardeningOptions(webrtc: .off, blockGeolocation: true)
        XCTAssertEqual(desired([chrome: forChrome, edge: forEdge, firefox: forFirefox]),
                       [chromeWebRTC: strict, edgeWebRTC: tun, edgeLocation: two, firefoxSwitch: yes, firefoxLocation: noLocation])
        // Switching one browser off leaves out exactly its targets.
        XCTAssertEqual(desired([chrome: forChrome, firefox: forFirefox]),
                       [chromeWebRTC: strict, firefoxSwitch: yes, firefoxLocation: noLocation])
        XCTAssertEqual(desired([:]), [:])
    }

    func testEachBrowserContributesIndependentlyOfTheOthers() {
        for options in everyChoice {
            var merged: [OwnedTarget: PlistValue] = [:]
            for (bundle, choice) in options {
                merged.merge(desired([bundle: choice])) { _, _ in
                    XCTFail("two browsers want the same target")
                    return .bool(false)
                }
            }
            XCTAssertEqual(desired(options), merged)
        }
    }

    func testAppsWithoutKeysProduceNothing() {
        let others = ["com.apple.Safari", "org.chromium.Chromium", "com.brave.Browser", "com.vivaldi.Vivaldi",
                      "com.tinyspeck.slackmacgap", "com.microsoft.Word", "app.zonecloak.ZoneCloak",
                      // Another channel is another app, a preference domain is not a bundle identifier, and spelling counts.
                      "com.google.Chrome.beta", "com.microsoft.Edge", "com.google.chrome", "ORG.MOZILLA.FIREFOX", ""]
        var options: [BundleID: HardeningOptions] = [:]
        for bundle in others {
            XCTAssertNil(HardenedBrowser(bundleID: bundle), bundle)
            XCTAssertEqual(desired([bundle: everything]), [:], bundle)
            options[bundle] = everything
        }
        XCTAssertEqual(desired(options), [:])
    }

    func testTheThreeBrowsersAreKnownByBundleIdentifierAndWriteToDistinctDomains() {
        XCTAssertEqual(HardenedBrowser(bundleID: "com.google.Chrome"), .chrome)
        XCTAssertEqual(HardenedBrowser(bundleID: "com.microsoft.edgemac"), .edge)
        XCTAssertEqual(HardenedBrowser(bundleID: "org.mozilla.firefox"), .firefox)
        XCTAssertEqual(HardenedBrowser.allCases.map(\.domain), ["com.google.Chrome", "com.microsoft.Edge", "org.mozilla.firefox"])
        // Every key lives in the domain of its own browser, and no two keys share a target.
        for key in PolicyKey.allCases {
            guard case .preference(let domain, _, _) = key.target else { return XCTFail("\(key) is not a preference") }
            XCTAssertEqual(domain, key.browser.domain, key.rawValue)
        }
        XCTAssertEqual(Set(PolicyKey.allCases.map(\.target)).count, PolicyKey.allCases.count)
    }

    // MARK: Experiment gates

    func testAKeySwitchedOffByAnExperimentIsLeftOut() {
        let all: [BundleID: HardeningOptions] = [chrome: everything, edge: everything, firefox: everything]
        let full = desired(all)
        XCTAssertEqual(full.count, 9)
        let targets: [PolicyKey: OwnedTarget] = [
            .chromeWebRTC: chromeWebRTC, .chromeGeolocation: chromeLocation,
            .edgeWebRTC: edgeWebRTC, .edgeGeolocation: edgeLocation,
            .firefoxDefaultAddressOnly: firefoxAddressOnly, .firefoxNoHost: firefoxNoHost,
            .firefoxProxyOnly: firefoxProxyOnly, .firefoxGeolocation: firefoxLocation,
        ]
        XCTAssertEqual(Set(targets.keys), Set(PolicyKey.allCases), "a new key needs a line here")
        for (key, target) in targets {
            XCTAssertEqual(key.target, target, key.rawValue)
            var expected = full
            expected[target] = nil
            XCTAssertEqual(desired(all, off: [key]), expected, key.rawValue)
        }
        XCTAssertEqual(desired(all, off: Set(PolicyKey.allCases)), [:])
    }

    func testTheFirefoxSwitchIsWantedOnlyTogetherWithAnotherFirefoxKey() {
        let webrtc: Set<PolicyKey> = [.firefoxDefaultAddressOnly, .firefoxNoHost, .firefoxProxyOnly]
        XCTAssertEqual(desired([firefox: everything], off: webrtc), [firefoxSwitch: yes, firefoxLocation: noLocation])
        XCTAssertEqual(desired([firefox: everything], off: webrtc.union([.firefoxGeolocation])), [:])
        XCTAssertEqual(desired([firefox: HardeningOptions(webrtc: .off)]), [:])
        // No other browser ever asks for it.
        XCTAssertNil(desired([chrome: everything, edge: everything])[firefoxSwitch])
    }

    func testGatesStartWithEveryKeyOnAndLoadTolerantly() throws {
        XCTAssertTrue(PolicyKey.allCases.allSatisfy(PolicyGates().allows))
        // The names are what experiment results are recorded under: they do not change.
        XCTAssertEqual(PolicyKey.allCases.map(\.rawValue), [
            "chromeWebRTC", "chromeGeolocation", "edgeWebRTC", "edgeGeolocation",
            "firefoxDefaultAddressOnly", "firefoxNoHost", "firefoxProxyOnly", "firefoxGeolocation",
        ])
        let gates = PolicyGates(off: [.edgeWebRTC, .chromeGeolocation])
        XCTAssertFalse(gates.allows(.edgeWebRTC))
        XCTAssertTrue(gates.allows(.chromeWebRTC))

        let data = try StateCoding.encode(gates)
        XCTAssertEqual(try StateCoding.decode(PolicyGates.self, from: data), gates)
        XCTAssertEqual(data, try StateCoding.encode(PolicyGates(off: [.chromeGeolocation, .edgeWebRTC])), "the stored form is sorted")
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(gates), as: UTF8.self), #"{"off":["chromeGeolocation","edgeWebRTC"]}"#)

        // Nothing recorded yet, and results that name a key this version does not have.
        XCTAssertEqual(try StateCoding.decode(PolicyGates.self, from: Data("{}".utf8)), PolicyGates())
        let newer = #"{"off":["firefoxNoHost","aKeyOfALaterVersion"],"alsoNew":1}"#
        XCTAssertEqual(try StateCoding.decode(PolicyGates.self, from: Data(newer.utf8)), PolicyGates(off: [.firefoxNoHost]))
    }

    // MARK: Firefox pre-flight

    func testFirefoxPreflightPassesWhenTheHigherLayersDoNotInterfere() {
        XCTAssertEqual(Adapters.firefoxPreflight(FirefoxPolicyLayers()), .available)
        // Other policies, and the two switches in the position that permits, do not block.
        let harmless = FirefoxPolicyLayers(
            system: ["EnterprisePoliciesEnabled": .bool(true), "DisableMacOSUserPolicies": .bool(false), "AnotherPolicy": .bool(true)],
            managed: ["DisableMacOSUserPolicies": .bool(false), "AnotherPolicy": .dict(["Locked": .bool(true)])])
        XCTAssertEqual(Adapters.firefoxBlocks(harmless), [])
        XCTAssertEqual(Adapters.firefoxPreflight(harmless), .available)
        XCTAssertEqual(Adapters.firefoxLayerKeys, ["DisableMacOSUserPolicies", "EnterprisePoliciesEnabled", "Permissions", "Preferences"])
    }

    func testFirefoxPreflightBlocksOnEachCondition() {
        let somePolicy = PlistValue.dict(["another.pref": .dict(["Value": .int(1), "Status": .string("locked")])])
        let cases: [(layers: FirefoxPolicyLayers, block: FirefoxBlock)] = [
            (FirefoxPolicyLayers(system: ["Preferences": somePolicy]), .policyTaken(policy: "Preferences", layer: .system)),
            (FirefoxPolicyLayers(managed: ["Preferences": somePolicy]), .policyTaken(policy: "Preferences", layer: .managed)),
            (FirefoxPolicyLayers(system: ["Permissions": somePolicy]), .policyTaken(policy: "Permissions", layer: .system)),
            (FirefoxPolicyLayers(managed: ["Permissions": somePolicy]), .policyTaken(policy: "Permissions", layer: .managed)),
            // An empty policy of that name is still a policy of that name.
            (FirefoxPolicyLayers(managed: ["Preferences": .dict([:])]), .policyTaken(policy: "Preferences", layer: .managed)),
            (FirefoxPolicyLayers(system: ["DisableMacOSUserPolicies": .bool(true)]), .userPoliciesDisabled(layer: .system)),
            (FirefoxPolicyLayers(managed: ["DisableMacOSUserPolicies": .bool(true)]), .userPoliciesDisabled(layer: .managed)),
            (FirefoxPolicyLayers(system: ["EnterprisePoliciesEnabled": .bool(false)]), .policiesDisabledBySystem),
        ]
        for (layers, block) in cases {
            XCTAssertEqual(Adapters.firefoxBlocks(layers), [block])
            XCTAssertEqual(Adapters.firefoxPreflight(layers), .unavailable(block))
            // Then nothing is wanted for Firefox, whatever was chosen, and the other browsers are not affected.
            for choice in choices {
                var options: [BundleID: HardeningOptions] = [chrome: HardeningOptions()]
                options[firefox] = choice
                XCTAssertEqual(desired(options, layers: layers), [chromeWebRTC: strict], "\(block)")
            }
        }
    }

    func testASwitchThatCannotBeReadForCertainCountsAsBlocking() {
        // Only an absent key or the plain boolean that permits lets Firefox through.
        for unclear in [PlistValue.int(0), .int(1), .string("false"), .string("true"), .dict([:])] {
            XCTAssertEqual(Adapters.firefoxPreflight(FirefoxPolicyLayers(managed: ["DisableMacOSUserPolicies": unclear])),
                           .unavailable(.userPoliciesDisabled(layer: .managed)), "\(unclear)")
            XCTAssertEqual(Adapters.firefoxPreflight(FirefoxPolicyLayers(system: ["EnterprisePoliciesEnabled": unclear])),
                           .unavailable(.policiesDisabledBySystem), "\(unclear)")
        }
    }

    func testOnlyTheSystemLevelSwitchOverridesTheUserLevelOne() {
        // The rule as designed names the system level only. What a managed-level "false" does is
        // not established; until it is, it is not treated as a block.
        XCTAssertEqual(Adapters.firefoxPreflight(FirefoxPolicyLayers(managed: ["EnterprisePoliciesEnabled": .bool(false)])), .available)
    }

    func testAllFirefoxBlocksAreListedWithTheMostGeneralFirst() {
        let layers = FirefoxPolicyLayers(
            system: ["Permissions": .dict([:]), "EnterprisePoliciesEnabled": .bool(false), "DisableMacOSUserPolicies": .bool(true)],
            managed: ["Preferences": .dict([:]), "DisableMacOSUserPolicies": .bool(true)])
        XCTAssertEqual(Adapters.firefoxBlocks(layers), [
            .userPoliciesDisabled(layer: .managed), .userPoliciesDisabled(layer: .system), .policiesDisabledBySystem,
            .policyTaken(policy: "Preferences", layer: .managed), .policyTaken(policy: "Permissions", layer: .system),
        ])
        XCTAssertEqual(Adapters.firefoxPreflight(layers), .unavailable(.userPoliciesDisabled(layer: .managed)))
    }

    func testTheLayersAreCollectedKeyByKeyFromTheFirefoxDomain() {
        var asked: [String] = []
        let layers = FirefoxPolicyLayers { layer, domain, key in
            asked.append("\(layer.rawValue) \(domain) \(key)")
            switch (layer, key) {
            case (.system, "EnterprisePoliciesEnabled"): return .bool(true)
            case (.managed, "Permissions"): return .dict([:])
            default: return nil
            }
        }
        XCTAssertEqual(layers, FirefoxPolicyLayers(system: ["EnterprisePoliciesEnabled": .bool(true)], managed: ["Permissions": .dict([:])]))
        XCTAssertEqual(asked.sorted(), [
            "managed org.mozilla.firefox DisableMacOSUserPolicies", "managed org.mozilla.firefox EnterprisePoliciesEnabled",
            "managed org.mozilla.firefox Permissions", "managed org.mozilla.firefox Preferences",
            "system org.mozilla.firefox DisableMacOSUserPolicies", "system org.mozilla.firefox EnterprisePoliciesEnabled",
            "system org.mozilla.firefox Permissions", "system org.mozilla.firefox Preferences",
        ])
        XCTAssertEqual(Adapters.firefoxPreflight(layers), .unavailable(.policyTaken(policy: "Permissions", layer: .managed)))
        XCTAssertEqual(Adapters.firefoxPreflight(FirefoxPolicyLayers { _, _, _ in nil }), .available)
    }

    // MARK: Through the manifest

    func testSwitchingBetweenModesKeepsTheOriginalPrior() {
        let outside = Outside()
        var manifest = Manifest()
        // The adapters never replace a value, so a prior other than "absent" cannot come from
        // them today. One is planted here to make it visible that every change of mode keeps it.
        manifest.record([ManifestEntry(target: chromeWebRTC, prior: .string("default"), ours: strict, writtenAt: 1)])
        outside.domains = ["com.google.Chrome": ["WebRtcIPHandling": strict]]

        let toTun = reconcile(outside, &manifest, input([chrome: HardeningOptions(webrtc: .tun)]), now: 20)
        XCTAssertEqual(toTun.ops, [.write(chromeWebRTC, tun)])
        XCTAssertEqual(toTun.record, [ManifestEntry(target: chromeWebRTC, prior: .string("default"), ours: tun, writtenAt: 20)])
        XCTAssertEqual(outside.read(chromeWebRTC), tun)

        let toStrict = reconcile(outside, &manifest, input([chrome: HardeningOptions(webrtc: .strict)]), now: 30)
        XCTAssertEqual(toStrict.record, [ManifestEntry(target: chromeWebRTC, prior: .string("default"), ours: strict, writtenAt: 30)])
        XCTAssertEqual(manifest.entries.count, 1)

        let off = reconcile(outside, &manifest, input([chrome: HardeningOptions(webrtc: .off)]), now: 40)
        XCTAssertEqual(off.ops, [.restore(chromeWebRTC, .string("default"))])
        XCTAssertEqual(outside.domains, ["com.google.Chrome": ["WebRtcIPHandling": .string("default")]])
        XCTAssertTrue(manifest.entries.isEmpty)
    }

    func testAKeyThatWasAbsentIsAbsentAgainAfterAnyNumberOfModeChanges() {
        let outside = Outside()
        var manifest = Manifest()
        for (step, mode) in [WebRTCMode.strict, .tun, .strict, .tun].enumerated() {
            let options = [chrome: HardeningOptions(webrtc: mode), edge: HardeningOptions(webrtc: mode)]
            let plan = reconcile(outside, &manifest, input(options), now: Timestamp(step))
            XCTAssertTrue(plan.isClean)
            XCTAssertEqual(manifest.entries.map(\.prior), [nil, nil], "the value written before is never taken for the prior")
        }
        XCTAssertEqual(outside.domains, ["com.google.Chrome": ["WebRtcIPHandling": tun], "com.microsoft.Edge": ["WebRtcLocalhostIpHandling": tun]])
        reconcile(outside, &manifest, input([:]), now: 99)
        XCTAssertEqual(outside.domains, [:])
        XCTAssertTrue(manifest.entries.isEmpty)
    }

    func testSwitchingFirefoxBetweenStrictAndTunTouchesOnlyTheStrictOnlyEntry() {
        let outside = Outside()
        var manifest = Manifest()
        reconcile(outside, &manifest, input([firefox: HardeningOptions(webrtc: .strict)]), now: 10)
        XCTAssertEqual(outside.domains, ["org.mozilla.firefox": [
            "EnterprisePoliciesEnabled": yes,
            "Preferences": .dict([
                "media.peerconnection.ice.default_address_only": locked,
                "media.peerconnection.ice.no_host": locked,
                "media.peerconnection.ice.proxy_only_if_behind_proxy": locked,
            ]),
        ]])

        let toTun = reconcile(outside, &manifest, input([firefox: HardeningOptions(webrtc: .tun)]), now: 20)
        XCTAssertEqual(toTun.ops, [.restore(firefoxProxyOnly, nil)])
        XCTAssertEqual(toTun.forget, [firefoxProxyOnly])
        XCTAssertTrue(toTun.record.isEmpty)
        XCTAssertEqual(outside.domains["org.mozilla.firefox"]?["Preferences"], .dict([
            "media.peerconnection.ice.default_address_only": locked,
            "media.peerconnection.ice.no_host": locked,
        ]))

        let toStrict = reconcile(outside, &manifest, input([firefox: HardeningOptions(webrtc: .strict)]), now: 30)
        XCTAssertEqual(toStrict.ops, [.write(firefoxProxyOnly, locked)])
        XCTAssertEqual(manifest.entries.count, 4)
    }

    func testTurningTheGeolocationBlockOnAndOff() {
        let outside = Outside()
        var manifest = Manifest()
        let without = input([chrome: HardeningOptions(), firefox: HardeningOptions(webrtc: .off)])
        let with = input([chrome: HardeningOptions(blockGeolocation: true), firefox: HardeningOptions(webrtc: .off, blockGeolocation: true)])

        reconcile(outside, &manifest, without, now: 10)
        XCTAssertEqual(outside.domains, ["com.google.Chrome": ["WebRtcIPHandling": strict]])

        let on = reconcile(outside, &manifest, with, now: 20)
        XCTAssertEqual(on.ops, [.write(chromeLocation, two), .write(firefoxSwitch, yes), .write(firefoxLocation, noLocation)])
        XCTAssertEqual(outside.domains, [
            "com.google.Chrome": ["WebRtcIPHandling": strict, "DefaultGeolocationSetting": two],
            "org.mozilla.firefox": ["EnterprisePoliciesEnabled": yes, "Permissions": .dict(["Location": noLocation])],
        ])

        let off = reconcile(outside, &manifest, without, now: 30)
        XCTAssertEqual(off.ops, [.restore(chromeLocation, nil), .restore(firefoxSwitch, nil), .restore(firefoxLocation, nil)])
        XCTAssertEqual(outside.domains, ["com.google.Chrome": ["WebRtcIPHandling": strict]])
        XCTAssertEqual(manifest.entries.map(\.target), [chromeWebRTC])
    }

    func testFirefoxEntriesNextToForeignEntriesLeaveThemUntouched() {
        let theirPreference = PlistValue.dict(["Value": .string("https://intranet.example/"), "Status": .string("locked")])
        let theirPermission = PlistValue.dict(["BlockNewRequests": .bool(true)])
        let outside = Outside()
        outside.domains = ["org.mozilla.firefox": [
            "EnterprisePoliciesEnabled": yes,
            "AnotherPolicy": .bool(true),
            "Preferences": .dict(["browser.startup.homepage": theirPreference]),
            "Permissions": .dict(["AnotherPermission": theirPermission]),
        ]]
        let before = outside.domains
        var manifest = Manifest()

        let plan = reconcile(outside, &manifest, input([firefox: everything]), now: 10)
        XCTAssertTrue(plan.isClean)
        XCTAssertEqual(plan.ops.map(\.target), [firefoxLocation, firefoxAddressOnly, firefoxNoHost, firefoxProxyOnly])
        XCTAssertEqual(outside.domains, ["org.mozilla.firefox": [
            "EnterprisePoliciesEnabled": yes,
            "AnotherPolicy": .bool(true),
            "Preferences": .dict([
                "browser.startup.homepage": theirPreference,
                "media.peerconnection.ice.default_address_only": locked,
                "media.peerconnection.ice.no_host": locked,
                "media.peerconnection.ice.proxy_only_if_behind_proxy": locked,
            ]),
            "Permissions": .dict(["AnotherPermission": theirPermission, "Location": noLocation]),
        ]])

        reconcile(outside, &manifest, input([:]), now: 20)
        XCTAssertEqual(outside.domains, before)
        XCTAssertTrue(manifest.entries.isEmpty)
        XCTAssertEqual(outside.violations, 0)
    }

    func testAForeignValueOnAWantedKeyIsReportedAndNotOverwritten() {
        let theirEntry = PlistValue.dict(["Value": .bool(false), "Status": .string("locked")])
        let outside = Outside()
        outside.domains = [
            "com.google.Chrome": ["WebRtcIPHandling": .string("default")],
            "com.microsoft.Edge": ["DefaultGeolocationSetting": .int(1)],
            "org.mozilla.firefox": ["Preferences": .dict(["media.peerconnection.ice.no_host": theirEntry])],
        ]
        var manifest = Manifest()

        let plan = reconcile(outside, &manifest, input([chrome: everything, edge: everything, firefox: everything]), now: 10)
        XCTAssertEqual(plan.foreign, [chromeWebRTC, edgeLocation, firefoxNoHost])
        XCTAssertFalse(plan.isClean)
        XCTAssertTrue(plan.conflicts.isEmpty)
        XCTAssertTrue(plan.ops.allSatisfy { !plan.foreign.contains($0.target) })
        XCTAssertTrue(plan.record.allSatisfy { !plan.foreign.contains($0.target) })
        XCTAssertEqual(outside.read(chromeWebRTC), .string("default"))
        XCTAssertEqual(outside.read(edgeLocation), .int(1))
        XCTAssertEqual(outside.read(firefoxNoHost), theirEntry)
        // The keys nobody else holds are written all the same.
        XCTAssertEqual(outside.read(chromeLocation), two)
        XCTAssertEqual(outside.read(edgeWebRTC), strict)
        XCTAssertEqual(outside.read(firefoxAddressOnly), locked)

        // It stays reported for as long as it is wanted, and a restore leaves it where it was.
        XCTAssertEqual(manifest.plan(desired: desired([chrome: everything, edge: everything, firefox: everything]),
                                     current: outside.read, now: 20).foreign, [chromeWebRTC, edgeLocation, firefoxNoHost])
        let restore = reconcile(outside, &manifest, input([:]), now: 30)
        XCTAssertTrue(restore.isClean)
        XCTAssertEqual(outside.domains, [
            "com.google.Chrome": ["WebRtcIPHandling": .string("default")],
            "com.microsoft.Edge": ["DefaultGeolocationSetting": .int(1)],
            "org.mozilla.firefox": ["Preferences": .dict(["media.peerconnection.ice.no_host": theirEntry])],
        ])
    }

    func testADictionaryKeyHeldAsSomethingElseIsForeignForEveryEntry() {
        let outside = Outside()
        outside.domains = ["org.mozilla.firefox": ["Preferences": .string("not a dictionary")]]
        var manifest = Manifest()
        let plan = reconcile(outside, &manifest, input([firefox: everything]), now: 10)
        XCTAssertEqual(plan.foreign, [firefoxAddressOnly, firefoxNoHost, firefoxProxyOnly])
        XCTAssertEqual(outside.domains["org.mozilla.firefox"]?["Preferences"], .string("not a dictionary"))
        XCTAssertEqual(outside.violations, 0)
    }

    func testEnterprisePoliciesEnabledFoundTrueIsNotClaimedAndSurvivesTheRestore() {
        let outside = Outside()
        outside.domains = ["org.mozilla.firefox": ["EnterprisePoliciesEnabled": yes]]
        var manifest = Manifest()

        let plan = reconcile(outside, &manifest, input([firefox: HardeningOptions()]), now: 10)
        XCTAssertTrue(plan.isClean)
        XCTAssertEqual(plan.ops.map(\.target), [firefoxAddressOnly, firefoxNoHost, firefoxProxyOnly])
        XCTAssertNil(manifest.entry(for: firefoxSwitch), "what was there before is not the tool's")

        let restore = reconcile(outside, &manifest, input([:]), now: 20)
        XCTAssertFalse(restore.ops.contains { $0.target == firefoxSwitch })
        XCTAssertEqual(outside.domains, ["org.mozilla.firefox": ["EnterprisePoliciesEnabled": yes]])
        XCTAssertTrue(manifest.entries.isEmpty)
    }

    func testEnterprisePoliciesEnabledWrittenByTheToolGoesAwayWithItsLastFirefoxKey() {
        let outside = Outside()
        var manifest = Manifest()
        let plan = reconcile(outside, &manifest, input([firefox: HardeningOptions(webrtc: .off, blockGeolocation: true)]), now: 10)
        XCTAssertEqual(plan.record.first, ManifestEntry(target: firefoxSwitch, prior: nil, ours: yes, writtenAt: 10))
        XCTAssertEqual(outside.read(firefoxSwitch), yes)
        // Hardening still on for Firefox, but nothing chosen any more.
        reconcile(outside, &manifest, input([firefox: HardeningOptions(webrtc: .off)]), now: 20)
        XCTAssertEqual(outside.domains, [:])
        XCTAssertTrue(manifest.entries.isEmpty)
    }

    func testEnterprisePoliciesEnabledHeldAsFalseBySomebodyElseIsReportedAndKept() {
        let outside = Outside()
        outside.domains = ["org.mozilla.firefox": ["EnterprisePoliciesEnabled": .bool(false)]]
        var manifest = Manifest()
        let plan = reconcile(outside, &manifest, input([firefox: HardeningOptions()]), now: 10)
        XCTAssertEqual(plan.foreign, [firefoxSwitch])
        XCTAssertEqual(outside.read(firefoxSwitch), .bool(false))
        // The entries are written all the same. Firefox does not read them while the switch is
        // not true, and the foreign switch in the plan is how the caller knows to say so.
        XCTAssertEqual(plan.ops.map(\.target), [firefoxAddressOnly, firefoxNoHost, firefoxProxyOnly])
        reconcile(outside, &manifest, input([:]), now: 20)
        XCTAssertEqual(outside.domains, ["org.mozilla.firefox": ["EnterprisePoliciesEnabled": .bool(false)]])
    }

    func testAPreflightThatStartsFailingTakesTheFirefoxKeysBack() {
        let outside = Outside()
        var manifest = Manifest()
        let options = [chrome: HardeningOptions(), firefox: everything]
        reconcile(outside, &manifest, input(options), now: 10)
        XCTAssertEqual(manifest.entries.count, 6)

        // The managed layer gains a "Preferences" policy of its own.
        let managed = FirefoxPolicyLayers(managed: ["Preferences": .dict([:])])
        let plan = reconcile(outside, &manifest, input(options, layers: managed), now: 20)
        XCTAssertTrue(plan.isClean)
        XCTAssertEqual(outside.domains, ["com.google.Chrome": ["WebRtcIPHandling": strict]])
        XCTAssertEqual(manifest.entries.map(\.target), [chromeWebRTC])
    }

    func testAKeySwitchedOffLaterIsTakenBack() {
        let outside = Outside()
        var manifest = Manifest()
        let options = [chrome: everything, edge: everything]
        reconcile(outside, &manifest, input(options), now: 10)
        let plan = reconcile(outside, &manifest, input(options, off: [.chromeGeolocation, .edgeWebRTC]), now: 20)
        XCTAssertEqual(plan.ops, [.restore(chromeLocation, nil), .restore(edgeWebRTC, nil)])
        XCTAssertEqual(outside.domains, ["com.google.Chrome": ["WebRtcIPHandling": strict], "com.microsoft.Edge": ["DefaultGeolocationSetting": two]])
    }

    /// A small deterministic generator, so that the walk below is the same on every run.
    private struct Dice {
        var state: UInt64
        mutating func roll(_ sides: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(sides))
        }
    }

    func testAnySequenceOfChangesLeavesNothingBehind() {
        let theirs: [String: [String: PlistValue]] = [
            "com.google.Chrome": ["AnotherKey": .string("kept")],
            "org.mozilla.firefox": [
                "Preferences": .dict(["another.pref": .dict(["Value": .int(1), "Status": .string("locked")])]),
                "Permissions": .dict(["AnotherPermission": .dict(["Locked": .bool(true)])]),
            ],
        ]
        var withSwitch = theirs
        withSwitch["org.mozilla.firefox"]?["EnterprisePoliciesEnabled"] = yes
        let layers = [
            FirefoxPolicyLayers(), FirefoxPolicyLayers(), FirefoxPolicyLayers(),
            FirefoxPolicyLayers(managed: ["Permissions": .dict([:])]),
            FirefoxPolicyLayers(system: ["EnterprisePoliciesEnabled": .bool(false)]),
        ]
        var dice = Dice(state: 20261128)

        for initial in [[:], theirs, withSwitch] {
            let outside = Outside()
            outside.domains = initial
            var manifest = Manifest()

            for step in 1...250 {
                var options: [BundleID: HardeningOptions] = [:]
                for bundle in [chrome, edge, firefox] { options[bundle] = choices[dice.roll(choices.count)] }
                var off: Set<PolicyKey> = []
                for key in PolicyKey.allCases where dice.roll(6) == 0 { off.insert(key) }
                let given = input(options, off: off, layers: layers[dice.roll(layers.count)])
                let wanted = Adapters.desired(for: given)

                let plan = reconcile(outside, &manifest, given, now: Timestamp(step))
                XCTAssertTrue(plan.isClean, "step \(step)")

                // The outside is what was there before with what is wanted now on top, and nothing else.
                let expected = Outside()
                expected.domains = initial
                for (target, value) in wanted { expected.write(target, value) }
                XCTAssertEqual(outside.domains, expected.domains, "step \(step)")

                // Planning again finds nothing left to do.
                let again = manifest.plan(desired: wanted, current: outside.read, now: Timestamp(step))
                XCTAssertTrue(again.ops.isEmpty && again.record.isEmpty && again.forget.isEmpty && again.isClean, "step \(step)")
            }

            reconcile(outside, &manifest, input([:]), now: 1000)
            XCTAssertEqual(outside.domains, initial)
            XCTAssertTrue(manifest.entries.isEmpty)
            XCTAssertEqual(outside.violations, 0)
        }
    }

    // MARK: The fixed list for uninstalling without the manifest

    func testTheFixedListIsExactlyThis() {
        // A line may be added here, never changed or removed: what an earlier release wrote must
        // stay removable after the payload has moved on.
        let expected: [KnownWrite] = [
            KnownWrite(target: chromeWebRTC, values: [strict, tun]),
            KnownWrite(target: chromeLocation, values: [two]),
            KnownWrite(target: edgeWebRTC, values: [strict, tun]),
            KnownWrite(target: edgeLocation, values: [two]),
            KnownWrite(target: firefoxSwitch, values: [yes], sharedSwitch: true),
            KnownWrite(target: firefoxAddressOnly, values: [locked]),
            KnownWrite(target: firefoxNoHost, values: [locked]),
            KnownWrite(target: firefoxProxyOnly, values: [locked]),
            KnownWrite(target: firefoxLocation, values: [noLocation]),
        ]
        XCTAssertEqual(Adapters.everWritten, expected)
        XCTAssertEqual(Set(Adapters.everWritten.map(\.target)).count, Adapters.everWritten.count, "one line per target")
    }

    func testTheFixedListCoversEverythingThatCanEverBeWanted() {
        var gateSets: [Set<PolicyKey>] = [[], Set(PolicyKey.allCases)]
        for key in PolicyKey.allCases {
            gateSets.append([key])
            gateSets.append(Set(PolicyKey.allCases).subtracting([key]))
        }
        var seen: Set<OwnedTarget> = []
        for options in everyChoice {
            for off in gateSets {
                for (target, value) in desired(options, off: off) {
                    XCTAssertTrue(Adapters.mayBeOurs(target, value), "\(target.displayName) = \(value) is missing from the fixed list")
                    seen.insert(target)
                }
            }
        }
        XCTAssertEqual(seen, Set(Adapters.everWritten.map(\.target)))
    }

    func testEveryCombinationOfGatesStaysInsideTheFixedList() {
        let keys = PolicyKey.allCases
        let most = [chrome: everything, edge: everything, firefox: everything]
        let mostWithTun = most.mapValues { _ in HardeningOptions(webrtc: .tun, blockGeolocation: true) }
        for mask in 0..<(1 << keys.count) {
            let off = Set(keys.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element))
            for options in [most, mostWithTun] {
                let ungated = desired(options)
                let wanted = desired(options, off: off)
                XCTAssertTrue(wanted.allSatisfy { Adapters.mayBeOurs($0.key, $0.value) }, "\(off)")
                // A gate only ever takes keys away.
                XCTAssertTrue(wanted.allSatisfy { ungated[$0.key] == $0.value }, "\(off)")
                XCTAssertTrue(off.allSatisfy { wanted[$0.target] == nil }, "\(off)")
            }
        }
    }

    func testEveryListedValueIsOneTheToolWritesToday() {
        // Holds while no payload has been retired. Once one has, its old values stay in the list
        // and are exempted here by name.
        var reachable: [OwnedTarget: [PlistValue]] = [:]
        for options in everyChoice {
            for (target, value) in desired(options) where !(reachable[target] ?? []).contains(value) {
                reachable[target, default: []].append(value)
            }
        }
        for known in Adapters.everWritten {
            let written = reachable[known.target] ?? []
            XCTAssertEqual(written.count, known.values.count, known.target.displayName)
            XCTAssertTrue(known.values.allSatisfy(written.contains), known.target.displayName)
        }
    }

    func testOnlyAListedValueMayBeTakenForTheTools() {
        XCTAssertTrue(Adapters.mayBeOurs(chromeWebRTC, strict))
        XCTAssertTrue(Adapters.mayBeOurs(chromeWebRTC, tun))
        XCTAssertFalse(Adapters.mayBeOurs(chromeWebRTC, .string("default")))
        XCTAssertFalse(Adapters.mayBeOurs(chromeLocation, .int(1)))
        XCTAssertFalse(Adapters.mayBeOurs(firefoxSwitch, .bool(false)))
        XCTAssertFalse(Adapters.mayBeOurs(firefoxNoHost, .dict(["Value": .bool(true), "Status": .string("default")])))
        XCTAssertFalse(Adapters.mayBeOurs(.preference(domain: "org.mozilla.firefox", key: "Preferences", subkey: nil), locked))
        XCTAssertFalse(Adapters.mayBeOurs(.preference(domain: "com.google.Chrome", key: "WebRtcLocalhostIpHandling", subkey: nil), strict))
        XCTAssertFalse(Adapters.mayBeOurs(.loginItem, yes))
        // The one value that proves nothing about who wrote it is marked as such.
        XCTAssertEqual(Adapters.everWritten.filter(\.sharedSwitch).map(\.target), [Adapters.firefoxSwitch])
    }

    func testOnlyListedTargetsMayBeHeld() {
        for target in [chromeWebRTC, chromeLocation, edgeWebRTC, edgeLocation, firefoxSwitch,
                       firefoxAddressOnly, firefoxNoHost, firefoxProxyOnly, firefoxLocation] {
            XCTAssertTrue(Adapters.mayHold(target), target.displayName)
        }
        let others: [OwnedTarget] = [
            .loginItem, .sessionEnv(name: "TZ"),
            // The same domains, but not a key or an entry of the tool's.
            .preference(domain: "com.google.Chrome", key: "AnotherKey", subkey: nil),
            .preference(domain: "com.google.Chrome", key: "WebRtcIPHandling", subkey: "AnEntry"),
            .preference(domain: "com.microsoft.Edge", key: "WebRtcIPHandling", subkey: nil),
            .preference(domain: "org.mozilla.firefox", key: "Preferences", subkey: nil),
            .preference(domain: "org.mozilla.firefox", key: "Preferences", subkey: "browser.startup.homepage"),
            .preference(domain: "org.mozilla.firefox", key: "Permissions", subkey: nil),
            .preference(domain: "org.mozilla.firefox", key: "EnterprisePoliciesEnabled", subkey: "Location"),
            .preference(domain: "com.apple.Safari", key: "WebRtcIPHandling", subkey: nil),
            .preference(domain: "", key: "", subkey: nil),
        ]
        for target in others {
            XCTAssertFalse(Adapters.mayHold(target), target.displayName)
        }
        // Whatever can be wanted may be held, and nothing else is ever wanted.
        for options in everyChoice {
            XCTAssertTrue(desired(options).keys.allSatisfy(Adapters.mayHold))
        }
    }

    // MARK: Display

    func testStatusListsTheWantedKeysByTheirDisplayNames() {
        let all = input([chrome: everything, edge: HardeningOptions(webrtc: .tun), firefox: everything])
        XCTAssertEqual(Adapters.status(of: chrome, all),
                       HardeningStatus(bundleID: chrome, support: .full, offers: [.webrtc, .geolocation], options: everything,
                                       webrtc: .whole(.strict), blocksGeolocation: true, wanted: [chromeWebRTC, chromeLocation]))
        XCTAssertEqual(Adapters.status(of: edge, all).webrtc, .whole(.tun))
        XCTAssertFalse(Adapters.status(of: edge, all).blocksGeolocation)
        XCTAssertEqual(Adapters.status(of: chrome, all).keys,
                       ["com.google.Chrome WebRtcIPHandling", "com.google.Chrome DefaultGeolocationSetting"])
        XCTAssertEqual(Adapters.status(of: edge, all).keys, ["com.microsoft.Edge WebRtcLocalhostIpHandling"])
        XCTAssertEqual(Adapters.status(of: firefox, all).keys, [
            "org.mozilla.firefox EnterprisePoliciesEnabled",
            "org.mozilla.firefox Preferences.media.peerconnection.ice.default_address_only",
            "org.mozilla.firefox Preferences.media.peerconnection.ice.no_host",
            "org.mozilla.firefox Preferences.media.peerconnection.ice.proxy_only_if_behind_proxy",
            "org.mozilla.firefox Permissions.Location",
        ])
        // Not switched on: supported, nothing wanted.
        XCTAssertEqual(Adapters.status(of: edge, input([:])),
                       HardeningStatus(bundleID: edge, support: .full, offers: [.webrtc, .geolocation], options: nil, wanted: []))
    }

    func testStatusAndDesiredStateAlwaysAgree() {
        let apps = [chrome, edge, firefox, "com.apple.Safari"]
        let blocked = FirefoxPolicyLayers(system: ["Preferences": .dict([:])])
        let conditions: [(off: Set<PolicyKey>, layers: FirefoxPolicyLayers)] = [
            ([], FirefoxPolicyLayers()), ([.firefoxProxyOnly, .chromeWebRTC], FirefoxPolicyLayers()), ([], blocked),
        ]
        for options in everyChoice {
            for condition in conditions {
                let given = input(options, off: condition.off, layers: condition.layers)
                let listed = apps.flatMap { Adapters.status(of: $0, given).wanted }
                XCTAssertEqual(Set(listed), Set(Adapters.desired(for: given).keys))
                XCTAssertEqual(listed.count, Set(listed).count)
            }
        }
    }

    func testSupportLevelsAndTheirReasons() {
        let blocked = FirefoxPolicyLayers(managed: ["Preferences": .dict([:])])
        let block = FirefoxBlock.policyTaken(policy: "Preferences", layer: .managed)

        XCTAssertEqual(Adapters.status(of: "com.apple.Safari", input(["com.apple.Safari": everything])),
                       HardeningStatus(bundleID: "com.apple.Safari", support: .none(.notControllable), options: everything))
        XCTAssertEqual(Adapters.status(of: "com.tinyspeck.slackmacgap", input([:])).support, .none(.notControllable))

        XCTAssertEqual(Adapters.status(of: firefox, input([firefox: everything], layers: blocked)),
                       HardeningStatus(bundleID: firefox, support: .none(.blocked(block)), options: everything))
        // The other browsers do not care about Firefox's policy layers.
        XCTAssertEqual(Adapters.status(of: chrome, input([chrome: everything], layers: blocked)).support, .full)

        // A browser whose keys are all switched off is not offered at all; with some left, only those features are.
        XCTAssertEqual(Adapters.status(of: edge, input([edge: everything], off: [.edgeWebRTC, .edgeGeolocation])),
                       HardeningStatus(bundleID: edge, support: .none(.withheld), options: everything))
        let partly = Adapters.status(of: edge, input([edge: everything], off: [.edgeWebRTC]))
        XCTAssertEqual(partly, HardeningStatus(bundleID: edge, support: .full, offers: [.geolocation], options: everything,
                                               webrtc: .whole(.off), blocksGeolocation: true, wanted: [edgeLocation]))
        XCTAssertEqual(Adapters.status(of: firefox, input([:], off: [.firefoxGeolocation])).offers, [.webrtc])
    }

    func testTheModesOfABrowserNeverAskForTheSameThing() {
        // Otherwise the keys alone could not say which mode is in force.
        for browser in HardenedBrowser.allCases {
            let whenStrict = Adapters.webrtcPayload(browser, .strict)
            let whenTun = Adapters.webrtcPayload(browser, .tun)
            XCTAssertFalse(whenStrict.isEmpty, browser.rawValue)
            XCTAssertFalse(whenTun.isEmpty, browser.rawValue)
            XCTAssertNotEqual(whenStrict, whenTun, browser.rawValue)
            XCTAssertTrue(Adapters.webrtcPayload(browser, .off).isEmpty, browser.rawValue)
        }
    }

    func testWhatIsShownAsInForceIsWhatTheWantedKeysAmountTo() {
        func status(_ bundle: BundleID, _ mode: WebRTCMode, off: Set<PolicyKey> = []) -> HardeningStatus {
            Adapters.status(of: bundle, input([bundle: HardeningOptions(webrtc: mode)], off: off))
        }
        for bundle in [chrome, edge, firefox] {
            XCTAssertEqual(status(bundle, .strict).webrtc, .whole(.strict), bundle)
            XCTAssertEqual(status(bundle, .tun).webrtc, .whole(.tun), bundle)
            XCTAssertEqual(status(bundle, .off).webrtc, .whole(.off), bundle)
            XCTAssertEqual(Adapters.status(of: bundle, input([:])).webrtc, .whole(.off), bundle)
        }
        XCTAssertEqual(status(chrome, .strict, off: [.chromeWebRTC]).webrtc, .whole(.off))

        // Firefox without its strict-only entry: what is left of "strict" is exactly "tun", and that is what is said.
        let weakened = status(firefox, .strict, off: [.firefoxProxyOnly])
        XCTAssertEqual(weakened.options?.webrtc, .strict)
        XCTAssertEqual(weakened.webrtc, .whole(.tun))
        XCTAssertEqual(weakened.wanted, [firefoxSwitch, firefoxAddressOnly, firefoxNoHost])
        XCTAssertEqual(Adapters.stateText(weakened, .en), "WebRTC (TUN / system VPN)")
        XCTAssertEqual(status(firefox, .tun, off: [.firefoxProxyOnly]).webrtc, .whole(.tun))

        // What is left is no mode at all: no mode is named.
        for mode in [WebRTCMode.strict, .tun] {
            let broken = status(firefox, mode, off: [.firefoxNoHost])
            XCTAssertEqual(broken.webrtc, .partial)
            XCTAssertEqual(Adapters.stateText(broken, .zhHans), "WebRTC（仅部分键）")
            XCTAssertEqual(Adapters.stateText(broken, .en), "WebRTC (some keys only)")
        }
        XCTAssertEqual(status(firefox, .tun, off: [.firefoxDefaultAddressOnly, .firefoxNoHost]).webrtc, .whole(.off))
        XCTAssertEqual(status(firefox, .strict, off: [.firefoxDefaultAddressOnly, .firefoxNoHost]).webrtc, .partial)
    }

    func testStateLinesInBothLanguages() {
        let mixed: [BundleID: HardeningOptions] = [
            chrome: everything, edge: HardeningOptions(webrtc: .tun),
            firefox: HardeningOptions(webrtc: .off, blockGeolocation: true), "com.apple.Safari": everything,
        ]
        let onlyFirefox = [firefox: everything]
        let managedPreferences = FirefoxPolicyLayers(managed: ["Preferences": .dict([:])])
        let systemPermissions = FirefoxPolicyLayers(system: ["Permissions": .dict([:])])
        let systemForbids = FirefoxPolicyLayers(system: ["DisableMacOSUserPolicies": .bool(true)])
        let managedForbids = FirefoxPolicyLayers(managed: ["DisableMacOSUserPolicies": .bool(true)])
        let systemSwitchedOff = FirefoxPolicyLayers(system: ["EnterprisePoliciesEnabled": .bool(false)])
        let discarded = ", so Firefox would discard the user-level one as a whole"
        let managedTaken = "Firefox    not available on this Mac: the managed level already has a Preferences policy" + discarded
        let systemTaken = "Firefox    not available on this Mac: the system level already has a Permissions policy" + discarded

        let lines: [(bundle: BundleID, name: String, given: HardeningInput, zh: String, en: String)] = [
            (chrome, "Chrome", input(mixed), "Chrome    WebRTC 严格 · 阻断定位", "Chrome    WebRTC strict · location block"),
            (edge, "Edge", input(mixed), "Edge    WebRTC（TUN / 系统级 VPN）", "Edge    WebRTC (TUN / system VPN)"),
            (firefox, "Firefox", input(mixed), "Firefox    阻断定位", "Firefox    location block"),
            ("com.apple.Safari", "Safari", input(mixed), "Safari    WebRTC 不可控", "Safari    WebRTC cannot be controlled here"),
            (chrome, "Chrome", input([:]), "Chrome    未开启", "Chrome    off"),
            (chrome, "Chrome", input([chrome: HardeningOptions(webrtc: .off)]), "Chrome    未开启", "Chrome    off"),
            (edge, "Edge", input([edge: everything], off: [.edgeWebRTC, .edgeGeolocation]),
             "Edge    未提供（测试未通过）", "Edge    not offered (it did not pass testing)"),
            (firefox, "Firefox", input(onlyFirefox, layers: managedPreferences),
             "Firefox    此 Mac 上不可用：受管级已有 Preferences 策略，用户级的同名策略会被整条丢弃", managedTaken),
            (firefox, "Firefox", input(onlyFirefox, layers: systemPermissions),
             "Firefox    此 Mac 上不可用：系统级已有 Permissions 策略，用户级的同名策略会被整条丢弃", systemTaken),
            (firefox, "Firefox", input(onlyFirefox, layers: systemForbids),
             "Firefox    此 Mac 上不可用：系统级设置了 DisableMacOSUserPolicies",
             "Firefox    not available on this Mac: DisableMacOSUserPolicies is set at the system level"),
            (firefox, "Firefox", input(onlyFirefox, layers: managedForbids),
             "Firefox    此 Mac 上不可用：受管级设置了 DisableMacOSUserPolicies",
             "Firefox    not available on this Mac: DisableMacOSUserPolicies is set at the managed level"),
            (firefox, "Firefox", input(onlyFirefox, layers: systemSwitchedOff),
             "Firefox    此 Mac 上不可用：系统级的 EnterprisePoliciesEnabled 不是 true",
             "Firefox    not available on this Mac: EnterprisePoliciesEnabled at the system level is not true"),
        ]
        for line in lines {
            let status = Adapters.status(of: line.bundle, line.given)
            XCTAssertEqual(Adapters.describe(status, name: line.name, language: .zhHans), line.zh)
            XCTAssertEqual(Adapters.describe(status, name: line.name, language: .en), line.en)
        }
        XCTAssertEqual(Adapters.supportText(.full, .zhHans), "支持")
        XCTAssertEqual(Adapters.supportText(.full, .en), "supported")
    }

    // MARK: Restart

    func testEveryBrowserWhoseKeysChangedNeedsARestart() {
        let outside = Outside()
        var manifest = Manifest()
        let all = [chrome: HardeningOptions(), edge: HardeningOptions(), firefox: HardeningOptions()]
        let first = reconcile(outside, &manifest, input(all), now: 10)
        XCTAssertEqual(Adapters.restartNeeded(after: first.ops), ["com.google.Chrome", "com.microsoft.edgemac", "org.mozilla.firefox"])

        // Taking keys back counts like writing them, and only the browser concerned is named.
        let second = reconcile(outside, &manifest, input([chrome: HardeningOptions(), firefox: HardeningOptions()]), now: 20)
        XCTAssertEqual(Adapters.restartNeeded(after: second.ops), ["com.microsoft.edgemac"])
        let third = reconcile(outside, &manifest, input([chrome: HardeningOptions(), firefox: HardeningOptions(webrtc: .tun)]), now: 30)
        XCTAssertEqual(Adapters.restartNeeded(after: third.ops), ["org.mozilla.firefox"])

        // Nothing changed, or nothing of a browser's.
        let fourth = reconcile(outside, &manifest, input([chrome: HardeningOptions(), firefox: HardeningOptions(webrtc: .tun)]), now: 40)
        XCTAssertEqual(Adapters.restartNeeded(after: fourth.ops), [])
        XCTAssertEqual(Adapters.restartNeeded(after: [.write(.loginItem, yes), .restore(.sessionEnv(name: "TZ"), nil)]), [])
    }

    func testEveryKeyBelongsToABrowserThatNeedsTheRestart() {
        for known in Adapters.everWritten {
            XCTAssertEqual(Adapters.restartNeeded(after: [.write(known.target, known.values[0])]).count, 1, known.target.displayName)
        }
        XCTAssertEqual(Adapters.browser(owning: edgeWebRTC), .edge)
        XCTAssertNil(Adapters.browser(owning: .loginItem))
        XCTAssertNil(Adapters.browser(owning: .preference(domain: "com.apple.Safari", key: "AnotherKey", subkey: nil)))
    }

    func testRestartNotice() {
        XCTAssertNil(Adapters.restartNotice(apps: [], language: .en))
        XCTAssertEqual(Adapters.restartNotice(apps: ["Chrome", "Firefox"], language: .zhHans), "重启后生效：Chrome, Firefox")
        XCTAssertEqual(Adapters.restartNotice(apps: ["Edge"], language: .en), "takes effect after a restart: Edge")
    }

    // MARK: Stored options

    func testOptionsFromAFileWithoutLaterFieldsTakeTheDefaults() throws {
        func decode(_ json: String) throws -> HardeningOptions {
            try StateCoding.decode(HardeningOptions.self, from: Data(json.utf8))
        }
        XCTAssertEqual(try decode("{}"), HardeningOptions(webrtc: .strict, blockGeolocation: false))
        XCTAssertEqual(try decode(#"{"webrtc":"tun"}"#), HardeningOptions(webrtc: .tun, blockGeolocation: false))
        XCTAssertEqual(try decode(#"{"blockGeolocation":true}"#), HardeningOptions(webrtc: .strict, blockGeolocation: true))
        XCTAssertEqual(try decode(#"{"webrtc":"off","blockGeolocation":true,"somethingNewer":[1]}"#),
                       HardeningOptions(webrtc: .off, blockGeolocation: true))
        // A mode this version does not know is not guessed at.
        XCTAssertThrowsError(try decode(#"{"webrtc":"relaxed"}"#))
        XCTAssertThrowsError(try decode(#"{"blockGeolocation":"yes"}"#))
    }

    func testOptionsRoundTripTheWayTheConfigurationWouldStoreThem() throws {
        let stored: [BundleID: HardeningOptions] = [
            chrome: HardeningOptions(),
            edge: HardeningOptions(webrtc: .off, blockGeolocation: true),
            firefox: HardeningOptions(webrtc: .tun, blockGeolocation: true),
        ]
        let data = try StateCoding.encode(stored)
        XCTAssertEqual(try StateCoding.decode([BundleID: HardeningOptions].self, from: data), stored)
        XCTAssertEqual(data, try StateCoding.encode(stored))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"webrtc\" : \"strict\""), text)
        XCTAssertTrue(text.contains("\"blockGeolocation\" : false"), text)
        XCTAssertEqual(WebRTCMode.allCases.map(\.rawValue), ["off", "strict", "tun"])
    }
}
