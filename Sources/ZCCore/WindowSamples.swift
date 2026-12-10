import Foundation

/// Named states of the window and the menu, made up, for the tests and for the pictures the test
/// scripts take: every page can be looked at in every state without bringing a Mac into that state.
public enum WindowSamples {
    /// The names `debug window --sample` and `debug dump --sample` take.
    public static let names: [String] = [
        "configured", "fresh", "frozen", "thawing", "frozenByAgent", "connecting", "off", "needsRestart", "confirm",
        "unstable", "stoppedFollowing", "manualZone", "direct", "notAccepted", "locationServices", "clientLocked",
        "loginNeedsApproval", "fixes", "migrated", "waitingForAdmin", "zoneSearch", "checkRunning", "checkPassed",
        "checkFailed", "environmentRunning", "environmentFound", "environmentClean", "manyApps", "longNames",
        "notInstalled", "helperSilent", "sessionEnding", "exitNotTaken", "notInstalledDevBuild", "notInstalledQuit",
        "confirmManualZone", "checkingNow",
        "updateUpToDate", "updateAvailable", "updateWaiting", "updateInstalling", "updateInstalled", "updateFailedSwap",
        "updateRefused", "updateOffVPN", "updateDNSOffVPN",
        "suggestions", "multiSelect", "automationOff", "stoppedFollowingZone", "ipv6NotNeeded",
        "agentJobOff", "agentJobNotLoaded", "agentJobHandingOver", "agentJobMissing", "agentJobMissingElsewhere",
        "dnsFollowWaiting", "dnsFollowInEffect", "dnsFollowRestored",
        // 0.4.5, workstream B.
        "newFixesOffer", "localNetworkPinned",
    ]

    /// The page each sample is about: where the window opens it.
    public static func page(_ name: String) -> WindowPage {
        sample(name)?.ui.page ?? .overview
    }

    /// One made-up state: what the agent would report, and what the user is doing in the window.
    public struct Sample: Sendable {
        public var input: WindowInput03
        public var ui: WindowUIState
    }

    /// A moment in January, so that no zone used here is on summer time.
    public static let now: Timestamp = 1_800_000_000
    /// The zones the samples are shown with, whatever the machine that draws them has.
    public static let zones = ZoneCatalog(names: ZoneCatalog.commonZones + [
        "America/Toronto", "Europe/Stockholm", "Europe/Kyiv", "America/Argentina/Buenos_Aires", "Asia/Ho_Chi_Minh",
    ])

    static let chrome = "com.google.Chrome"
    static let edge = "com.microsoft.edgemac"
    static let firefox = "org.mozilla.firefox"
    static let safari = "com.apple.Safari"
    static let word = "com.microsoft.Word"
    static let slack = "com.tinyspeck.slackmacgap"
    static let clashVerge = "io.github.clash-verge-rev.clash-verge-rev"
    static let home = "/Users/sample"
    /// The zone this made-up Mac is really in. The agent may have measured it (an exit that turned
    /// out to be the home network); no page and no menu may ever show it. One that no list in the
    /// window offers, so that a test can look for it.
    static let realZone = "Asia/Kathmandu"
    /// A node named after a place, as users name them. Nothing may ever show it.
    static let nodeName = "JP Tokyo 01 (home relay)"

    static let installed: [AppCandidate] = [
        AppCandidate(bundleID: chrome, name: "Google Chrome", path: "/Applications/Google Chrome.app", isRunning: true),
        AppCandidate(bundleID: edge, name: "Microsoft Edge", path: "/Applications/Microsoft Edge.app"),
        AppCandidate(bundleID: firefox, name: "Firefox", path: "/Applications/Firefox.app"),
        AppCandidate(bundleID: safari, name: "Safari", path: "/Applications/Safari.app", isRunning: true),
        AppCandidate(bundleID: word, name: "Microsoft Word", path: "/Applications/Microsoft Word.app"),
        AppCandidate(bundleID: slack, name: "Slack", path: "/Applications/Slack.app", isRunning: true),
        AppCandidate(bundleID: "com.apple.Notes", name: "Notes", path: "/System/Applications/Notes.app"),
        AppCandidate(bundleID: "com.apple.mail", name: "Mail", path: "/System/Applications/Mail.app"),
        AppCandidate(bundleID: "com.tencent.xinWeChat", name: "微信", path: "/Applications/WeChat.app"),
        AppCandidate(bundleID: "com.openai.chat", name: "ChatGPT", path: "/Applications/ChatGPT.app"),
        AppCandidate(bundleID: "com.apple.Terminal", name: "Terminal", path: "/System/Applications/Utilities/Terminal.app"),
        AppCandidate(bundleID: "com.apple.finder", name: "Finder", path: "/System/Library/CoreServices/Finder.app", isRunning: true),
        AppCandidate(bundleID: clashVerge, name: "Clash Verge", path: "/Applications/Clash Verge.app", isRunning: true),
        AppCandidate(bundleID: "app.zonecloak.ZoneCloak", name: "ZoneCloak", path: "/Applications/ZoneCloak.app", isAgent: true, isRunning: true),
        AppCandidate(bundleID: "com.example.portable", name: "Portable Tool", path: "/Users/sample/Downloads/Portable Tool.app"),
    ]

    static func app(_ bundleID: BundleID, _ path: String, children: Bool = false) -> ProtectedApp {
        // As the helper lists them: with the paths it resolved when they were protected.
        let resolved = bundleID == safari ? "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app" : path
        let executable = resolved + "/Contents/MacOS/" + (path.split(separator: "/").last.map { String($0.dropLast(4)) } ?? "app")
        return ProtectedApp(bundleID: bundleID, bundlePath: path, includeForeignChildren: children, resolvedBundlePath: resolved,
                            resolvedExecutable: executable)
    }

    static let usualApps: [ProtectedApp] = [
        app(chrome, "/Applications/Google Chrome.app"),
        app(safari, "/Applications/Safari.app"),
        app(firefox, "/Applications/Firefox.app"),
        app("com.apple.Terminal", "/System/Applications/Utilities/Terminal.app", children: true),
    ]

    static let usualFixes: [FixID: FixStatus] = [
        .locationServicesOff: .applied, .cityKeysRemoved: .applied, .genericComputerName: .applied, .ipv6OffOnPhysical: .pending,
        .ipconfigVerboseOff: .applied,
        // 0.4.5: on by default on a fresh install.
        .routerAddressQueriesBlocked: .applied, .neutralTimeServer: .applied,
    ]

    static func helper(enabled: Bool = true, following: HelperRecord.Following = .following, accepted: ZoneID? = "Asia/Tokyo",
                       apps: [ProtectedApp] = usualApps, frozen: Bool = false, reasons: [LockReason] = [],
                       exit: ExitState = .confirmed("Asia/Tokyo"), fixes: [FixID: FixStatus] = usualFixes,
                       cannotHide: [CannotHide] = [.helperVisible, .linkChangeTime], sessionEnding: Bool = false,
                       zoneGuardAlarm: Bool = false) -> HelperStatus {
        var record = HelperRecord()
        record.enabled = enabled
        record.following = following
        record.acceptedZone = accepted
        record.protectedApps = apps
        let lock = LockState(frozen: frozen, reasons: reasons, since: now - 40, clearSince: frozen && reasons.isEmpty ? now - 1 : nil)
        return HelperStatus(record: record, lock: lock, exit: exit, fixes: fixes, cannotHide: cannotHide, sessionEnding: sessionEnding,
                            zoneGuardAlarm: zoneGuardAlarm)
    }

    static func client(_ mode: ClientMode = .global, tun: Bool? = true) -> ClientObservation {
        ClientObservation(running: ["clash-verge-rev"],
                          status: .read(ClientState(mode: mode, tunEnabled: tun, tunDevice: "utun1024", globalNode: nodeName),
                                        core: .mihomo, clientID: "clash-verge-rev", source: .socket))
    }

    // swiftlint:disable:next function_parameter_count
    static func input(_ helper: HelperStatus?, client: ClientObservation? = client(), exit: ExitFollowStatus = .confirmed("Asia/Tokyo"),
                      dnsFakeIP: Bool? = true, silent: Double? = nil, job: LaunchPolicy.JobStanding? = .isTheJob,
                      restart: [BundleID] = [],
                      evidence: ExitProposalSubmission.Evidence? = .throughNode,
                      agentFixes: [FixID: FixStatus] = [.regionFollowsExit: .applied, .cityKeysRemoved: .applied],
                      installed helperInstalled: Bool? = true, holdsApps: Bool = true, exitNotTaken: Bool = false) -> WindowInput03 {
        let protection = ProtectionSnapshot(helper: helper, client: client, exit: exit, dnsFakeIP: dnsFakeIP, helperSilentFor: silent,
                                            agentJob: job, appsToRestart: restart, agentHoldsApps: holdsApps,
                                            helperInstalled: helperInstalled, exitNotTaken: exitNotTaken)
        var made = WindowInput03(protection: protection, helper: helper, client: client, dnsFakeIP: dnsFakeIP, exitEvidence: evidence,
                                 agentFixes: agentFixes, installed: installed, zones: zones, version: "0.3.0", language: .en,
                                 repository: "example/zonecloak", userHome: home, now: now)
        // The region format was set for the exit's country (Settings names it).
        if agentFixes[.regionFollowsExit] == .applied { made.regionCountry = "JP" }
        // The VPN location's country, once the helper confirmed the exit in Tokyo (0.4.4).
        if case .confirmed(let zone)? = helper?.exit, zone == "Asia/Tokyo" { made.exitCountry = "JP" }
        return made
    }

    static let passedSelfTest = SelfTestReport(results: Dictionary(uniqueKeysWithValues: SelfTestCheck.allCases.map { ($0, .pass) }))
    static let failedSelfTest = SelfTestReport(results: [
        .systemIntegrity: .attention, .zoneList: .pass, .resolver: .fail, .preboot: .attention, .locationServices: .unknown,
        .automaticZone: .pass, .agentSigning: .pass,
    ])

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    public static func sample(_ name: String) -> Sample? {
        var made = input(helper())
        var ui = WindowUIState()
        switch name {
        case "configured":
            break
        case "fresh":
            // Just installed: nothing on the list yet, no exit accepted, the fixes still to come.
            made = input(helper(accepted: nil, apps: [], frozen: true, reasons: [.exitUnconfirmed], exit: .unconfirmed,
                                fixes: [.locationServicesOff: .pending, .cityKeysRemoved: .pending, .genericComputerName: .notWanted,
                                        .ipconfigVerboseOff: .applied]),
                         exit: .unconfirmed, evidence: nil, agentFixes: [.regionFollowsExit: .pending])
        case "frozen":
            // The VPN dropped: the tunnel is gone and the client says its TUN is off.
            made = input(helper(frozen: true, reasons: [.noTunnel, .dnsOutsideTunnel, .clientTunOff, .exitUnconfirmed], exit: .unconfirmed),
                         client: client(tun: false), exit: .unconfirmed, dnsFakeIP: false)
        case "thawing":
            made = input(helper(frozen: true))
        case "frozenByAgent":
            made = input(helper(frozen: false), silent: 40)
        case "connecting":
            made = input(nil, exit: .unconfirmed, silent: 3, evidence: nil)
        case "notInstalled":
            // Opened from a download, never installed: no system helper, nothing to freeze (field review INST-1).
            made = input(nil, exit: .unconfirmed, silent: 60, evidence: nil, agentFixes: [:], installed: false, holdsApps: false)
        case "notInstalledDevBuild":
            // The same from a build that is no release: there is no install command to show.
            made = input(nil, exit: .unconfirmed, silent: 60, evidence: nil, agentFixes: [:], installed: false, holdsApps: false)
            made.version = "0.3.1-dev"
        case "notInstalledQuit":
            // What another page of such a copy says, and what it asks before it quits: nothing waits
            // for a helper that does not exist, and no launchd job starts this copy again.
            made = input(nil, exit: .unconfirmed, silent: 60, evidence: nil, agentFixes: [:], installed: false, holdsApps: false)
            ui.page = .settings
            ui.pending = .quit
        case "helperSilent":
            // The helper stopped answering, and the agent holds no list of apps to freeze in its place.
            made = input(nil, exit: .unconfirmed, silent: 60, evidence: nil, holdsApps: false)
        case "sessionEnding":
            // Logging out or shutting down: the helper suspends the lock for up to three minutes.
            made = input(helper(sessionEnding: true))
        case "exitNotTaken":
            // The agent located the exit twice; the helper took neither: an exit in the Mac's own zone,
            // and a client that cannot be read to show the check going through a node.
            made = input(helper(frozen: true, reasons: [.exitUnconfirmed], exit: .unconfirmed),
                         client: ClientObservation(running: ["clash-verge-rev"], status: .locked), exit: .confirmed(realZone),
                         dnsFakeIP: nil, evidence: .unverified, exitNotTaken: true)
        case "checkingNow":
            // Check Now was clicked: the agent is measuring the VPN location again, and says so
            // until that check concludes.
            made = input(helper())
            made.protection.manualCheck.running = true
        case "off":
            made = input(helper(enabled: false))
        case "needsRestart":
            made = input(helper(apps: usualApps + [app(slack, "/Applications/Slack.app")]), restart: [chrome, slack])
        case "confirm":
            made = input(helper(apps: usualApps + [app(slack, "/Applications/Slack.app")]), restart: [chrome, slack])
            ui.pending = .restartApps([chrome])
        case "suggestions":
            // Just installed, on the Apps page: the browsers, chat and AI apps found here are
            // ticked already (one unticked by the user), and one button protects them.
            made = input(helper(accepted: nil, apps: [], frozen: true, reasons: [.exitUnconfirmed], exit: .unconfirmed,
                                fixes: [.locationServicesOff: .pending, .cityKeysRemoved: .pending, .genericComputerName: .notWanted,
                                        .ipconfigVerboseOff: .applied]),
                         exit: .unconfirmed, evidence: nil, agentFixes: [.regionFollowsExit: .pending])
            ui.page = .apps
            ui.unpicked = [slack.lowercased()]
        case "multiSelect":
            // Two more apps ticked on the Apps page: one request adds both.
            ui.page = .apps
            ui.picked = [AppPick(bundleID: word, path: "/Applications/Microsoft Word.app"),
                         AppPick(bundleID: "com.tencent.xinWeChat", path: "/Applications/WeChat.app")]
        case "automationOff":
            // Both switches of what ZoneCloak does by itself, turned off.
            made.automation = AutomationSettings(notifications: false, restartApps: false)
            ui.page = .settings
        case "stoppedFollowingZone":
            // Following stopped: the Zone page says that it resumes by itself.
            made = input(helper(following: .stopped, frozen: true, reasons: [.exitStoppedFollowing], exit: .stoppedFollowing),
                         exit: .stoppedFollowing)
            ui.page = .zone
        case "confirmManualZone":
            // The question before an administrator sets the zone by hand.
            ui.page = .zone
            ui.pending = .setManualZone("Europe/Berlin")
        case "unstable":
            made = input(helper(frozen: true, reasons: [.exitUnstable], exit: .unstable), exit: .unstable)
        case "stoppedFollowing":
            made = input(helper(following: .stopped, frozen: true, reasons: [.exitStoppedFollowing], exit: .stoppedFollowing),
                         exit: .stoppedFollowing)
        case "manualZone":
            made = input(helper(following: .manual, accepted: "Europe/Berlin", exit: .confirmed("Europe/Berlin")))
            ui.page = .zone
        case "direct":
            // The exit was this network: the agent located it (the real zone) and the helper refused
            // it. Nobody can read the client to tell.
            made = input(helper(frozen: true, reasons: [.exitDirect], exit: .direct),
                         client: ClientObservation(running: ["clash-verge-rev"], status: .locked), exit: .confirmed(realZone),
                         dnsFakeIP: nil, evidence: .unverified)
        case "notAccepted":
            made = input(helper(frozen: true, reasons: [.exitUnconfirmed], exit: .unconfirmed), exit: .confirmed(realZone),
                         evidence: .unverified)
        case "locationServices":
            var fixes = usualFixes
            fixes[.locationServicesOff] = .cannotOnThisMac
            made = input(helper(frozen: true, reasons: [.locationServicesOn], fixes: fixes,
                                cannotHide: [.helperVisible, .linkChangeTime, .locationServicesStillOn]))
        case "clientLocked":
            // The field report's Mac before 0.3.1: a client nobody can read and DNS answered on this
            // Mac, not yet probed. Nothing can be checked until the DNS is in order.
            made = input(helper(frozen: true, reasons: [.dnsUnknown, .exitUnconfirmed], exit: .unconfirmed),
                         client: ClientObservation(running: ["clash-verge-rev"], status: .locked), exit: .unconfirmed,
                         dnsFakeIP: nil, evidence: nil)
        case "loginNeedsApproval":
            // launchd's job for the agent is switched off in Login Items: the Overview says what to do about it.
            made = input(helper(), job: .switchedOff)
        case "agentJobOff":
            // The same, as 0.4.1 measures it: the listing says the job is switched off.
            made = input(helper(), job: .switchedOff)
        case "agentJobNotLoaded":
            // Switched on, and launchd has not loaded it (it would at the next login), or refused to
            // start it: log out and in, and the button to look again.
            made = input(helper(), job: .notLoaded)
        case "agentJobHandingOver":
            // A copy opened by hand while launchd's job can run the agent: it leaves the agent to the
            // job as soon as it may, and asks for nothing meanwhile.
            made = input(helper(), job: .handingOver)
        case "agentJobMissing":
            // launchd does not have the job and no file of it was found (0.4.2): one click puts it back.
            made = input(helper(), job: .noJobFile)
        case "agentJobMissingElsewhere":
            // The same, seen from a copy that is not /Applications/ZoneCloak.app: it cannot put the
            // job back, and is offered the install command instead of the button.
            made = input(helper(), job: .noJobFile)
            made.jobRestorable = false
        case "dnsFollowWaiting", "dnsFollowInEffect", "dnsFollowRestored":
            // System DNS follows the VPN (0.4.4), turned on: waiting for the VPN, in effect, and
            // put back after the VPN dropped.
            var fixes = usualFixes
            fixes[.systemDNSFollowsVPN] = name == "dnsFollowInEffect" ? .applied : .pending
            made = input(helper(fixes: fixes))
            made.dnsFollowDropped = name == "dnsFollowRestored"
        case "newFixesOffer":
            // A Mac updated from 0.4.4: the new fixes are off, and the overview offers them.
            var fixes = usualFixes
            fixes[.routerAddressQueriesBlocked] = nil
            fixes[.neutralTimeServer] = nil
            made = input(helper(fixes: fixes))
        case "localNetworkPinned":
            // The lease kept by hand, and the router's address queries blocked (0.4.5).
            var fixes = usualFixes
            fixes[.localNetworkDetailsHidden] = .applied
            made = input(helper(fixes: fixes))
        case "fixes":
            made = input(helper(fixes: [.locationServicesOff: .applied, .cityKeysRemoved: .applied, .genericComputerName: .notWanted,
                                        .ipv6OffOnPhysical: .cannotOnThisMac, .ipconfigVerboseOff: .pending, .automaticZoneOff: .applied]),
                         agentFixes: [.regionFollowsExit: .pending, .cityKeysRemoved: .applied])
        case "migrated":
            made = input(helper())
            made.migrationNotes = [.scopeDropped(.session), .chosenZoneReplaced, .ownZoneDropped(firefox), .realZoneDropped(word),
                                   .notProtected(clashVerge, .vpnClient), .notProtected("com.example.portable", .outsideApplications)]
        case "waitingForAdmin":
            made = input(helper())
            ui.page = .apps
            ui.awaitingAdministrator = true
        case "zoneSearch":
            ui.page = .zone
            ui.zoneQuery = "to"
        case "checkRunning":
            made.selfTest = .running
            ui.page = .check
        case "checkPassed":
            made.selfTest = .finished(passedSelfTest)
            ui.page = .check
        case "checkFailed":
            made = input(helper(cannotHide: [.helperVisible, .linkChangeTime, .prebootStale, .cityKeysReturned, .webContentNotFrozen]))
            made.selfTest = .finished(failedSelfTest)
            ui.page = .check
        case "environmentRunning":
            made.environment = .running
            ui.page = .check
        case "environmentFound":
            made.environment = .finished(environmentFound)
            ui.page = .check
        case "environmentClean":
            made.environment = .finished(environmentClean)
            ui.page = .check
        case "ipv6NotNeeded":
            // A minute after an environment check that found IPv4 and no public IPv6 address of the
            // Mac's own: the IPv6 line has nothing to wait for (0.4.1).
            made.environment = .finished(environmentClean)
            made.environmentAt = now - 60
        case "manyApps":
            // A full list: as many apps as the helper takes.
            var apps: [ProtectedApp] = []
            var found = installed
            for index in 0..<HelperChannel.maxProtectedApps {
                let bundleID = "com.example.app\(index)"
                let path = "/Applications/Example App \(index + 1).app"
                apps.append(app(bundleID, path, children: index % 5 == 0))
                found.append(AppCandidate(bundleID: bundleID, name: "Example App \(index + 1)", path: path))
            }
            made = input(helper(apps: apps), restart: ["com.example.app3"])
            made.installed = found
            ui.page = .apps
        case "longNames":
            let bundleID = "com.example.remote-desktop.internal-preview"
            let path = "/Applications/Example Remote Desktop Connection Manager (Internal Preview Build).app"
            made = input(helper(apps: usualApps + [app(bundleID, path, children: true)]), restart: [bundleID])
            made.installed.append(AppCandidate(bundleID: bundleID, name: "Example Remote Desktop Connection Manager (Internal Preview Build)",
                                               path: path))
            ui.page = .apps
            ui.message = WindowUIState.Message(text: Strings.text(.msgRefused, .en), tone: .problem)
        default:
            guard let update = updateSample(name) else { return nil }
            made.update = update.view
            if case .installed(let version) = update.view.status { made.version = version.description }
            ui.page = update.page
            ui.pending = update.pending
        }
        return Sample(input: made, ui: ui)
    }

    /// The samples about updates (0.4.0): the usual Mac, with the updater in one state each. The
    /// version offered is made up, like the archive's digest.
    private static func updateSample(_ name: String) -> (view: UpdateView, page: WindowPage, pending: WindowAction?)? {
        guard let version = ReleaseVersion("0.4.1") else { return nil }
        let digest = String(repeating: "5a", count: 32)
        func failed(_ kind: UpdateFailureKind, proven: ReleaseVersion? = nil) -> UpdateStatus {
            .failed(UpdateState.Failure(zipSHA256: digest, kind: kind, at: now - 600, provenVersion: proven))
        }
        switch name {
        case "updateUpToDate":
            return (UpdateView(status: .upToDate(checkedAt: now - 2 * 3600)), .settings, nil)
        case "updateAvailable":
            // The user chose to be told: the overview offers the install.
            return (UpdateView(mode: .notify, status: .available(version)), .overview, nil)
        case "updateWaiting":
            return (UpdateView(status: .waitingForQuiet(version), downloaded: true), .settings, nil)
        case "updateInstalling":
            return (UpdateView(status: .installing(version), canCheck: false, downloaded: true), .settings, nil)
        case "updateInstalled":
            return (UpdateView(status: .installed(version)), .settings, nil)
        case "updateFailedSwap":
            // Proven by the helper, and then not put in place: the one failure with a command.
            return (UpdateView(status: failed(.swap(.helperNotStarted), proven: version)), .overview, nil)
        case "updateRefused":
            // Not the published build: said, and nothing offered.
            return (UpdateView(status: failed(.refused(.provenance))), .overview, nil)
        case "updateOffVPN":
            // "Check now" without the VPN: asked first.
            return (UpdateView(status: .checkFailed(at: now - 26 * 3600), tunnel: false), .settings, .checkForUpdates)
        case "updateDNSOffVPN":
            // The route is the tunnel's, DNS is answered outside it (0.4.1): the section says what
            // automatic checks wait for, and "Check now" is asked first.
            return (UpdateView(status: .upToDate(checkedAt: now - 30 * 3600), tunnel: true, dnsThroughTunnel: false), .settings,
                    .checkForUpdates)
        default:
            return nil
        }
    }

    /// What the environment check finds on a Mac in the state 0.2 leaves it: the VPN carries
    /// IPv4, and nearly everything else still points at the real place: since 0.4.4 also the
    /// Wi‑Fi nearby, the region the Mac was made for, the router and the network.
    public static let environmentFound: EnvironmentFacts = {
        var facts = EnvironmentFacts(
            os: "27.3 (26D5031c)", sip: .enabled, systemZone: "Asia/Shanghai", storedCityZones: ["Asia/Shanghai"],
            locationServices: true, automaticZone: nil, proxy: .none, ipv4: .tunnel, ipv6: .physical, dns: [.physical],
            globalIPv6OutsideTunnel: true, computerNameLooksPersonal: true,
            wifiCountryCode: "CN", deviceRegion: "CH/A", routerMACReadable: true, dhcpNamesISP: true,
            savedWiFiNetworks: 12)
        // 0.4.5 (workstream B): the network names its provider, the Wi‑Fi sees the hardware
        // address, and the router tells any app the public address.
        facts.dhcpExposure = .details
        facts.estimatedCountry = "CN"
        facts.wifiHardwareAddress = true
        facts.routerAnswersPublicAddress = true
        // 0.4.6 (workstream B): the router advertises DNS over IPv6, Wi‑Fi is on, a name and a
        // printer look like a place, someone added a root, Chrome remembers the real country.
        facts.ipv6RouterAdvertised = true
        facts.wifiOn = true
        facts.namesPlaceOrPerson = 1
        facts.printers = 2
        facts.printersPlaceOrPerson = 1
        facts.userAddedRoots = 1
        facts.bonjourBrowsable = true
        facts.chromeCountry = "CN"
        return facts
    }()

    /// And on one set up as the check advises: wired, with Wi‑Fi off, a Mac of the VPN location's
    /// country.
    public static let environmentClean: EnvironmentFacts = {
        var facts = EnvironmentFacts(
            os: "27.3 (26D5031c)", sip: .enabled, systemZone: "Asia/Tokyo", storedCityZones: [], locationServices: false,
            automaticZone: true, proxy: .none, ipv4: .tunnel, ipv6: .none, dns: [.tunnel], fakeIPDNS: true,
            globalIPv6OutsideTunnel: false, computerNameLooksPersonal: false,
            wifiCountryCode: "", deviceRegion: "J/A", routerMACReadable: false, dhcpNamesISP: false,
            savedWiFiNetworks: 0)
        // 0.4.5: the helper keeps the lease by hand and blocks the router's address queries; the
        // Wi‑Fi (when on) uses a private address.
        facts.dhcpExposure = .details
        facts.localDetailsHidden = true
        facts.estimatedCountry = "JP"
        facts.pinnedDNSFromNetwork = false
        facts.wifiHardwareAddress = false
        facts.routerQueriesBlocked = true
        // 0.4.6: the IPv6 fix keeps the advertised DNS from being read, the names say nothing,
        // there is no printer and no added root, Chrome remembers the VPN location's country.
        facts.ipv6RouterAdvertised = false
        facts.ipv6OffApplied = true
        facts.wifiOn = false
        facts.namesPlaceOrPerson = 0
        facts.printers = 0
        facts.userAddedRoots = 0
        facts.bonjourBrowsable = true
        facts.chromeCountry = "JP"
        return facts
    }()

    /// The window as it would look in that state, on the page the sample is about or another one.
    public static func content(_ name: String, page: WindowPage? = nil, language: Language) -> WindowContent? {
        guard var made = sample(name) else { return nil }
        if let page = page { made.ui.page = page }
        made.input.language = language
        var content = WindowModel.build(made.input, ui: made.ui)
        content.windowTitle = title(name)
        return content
    }

    /// The status menu in that state.
    public static func menu(_ name: String, language: Language) -> [MenuItem]? {
        guard var made = sample(name) else { return nil }
        made.input.language = language
        return MenuModel.build(made.input)
    }

    /// The menu-bar item of a sample (0.4.3): the glyph's variant, and the word next to it.
    public static func menuStatus(_ name: String, language: Language) -> (state: MenuStatusState, mark: String)? {
        guard var made = sample(name) else { return nil }
        made.input.language = language
        return (MenuModel.statusState(made.input), MenuModel.statusMark(made.input))
    }

    /// What a window that shows a made-up state is called: nobody who sees it takes it for the
    /// state of the tool.
    public static func title(_ name: String) -> String {
        "ZoneCloak — sample: \(name)"
    }
}
