import AppKit
import ZCCore
import ZCMac

/// What the window and the status menu show, made from the agent (`WindowInput03`, which the
/// window's own work defines), and what a click asks of the agent, carried out and answered once
/// (`WindowEffect` → `WindowAnswer`).
///
/// The helper answers an administrator's request with accepted, refused or "needs an
/// administrator" and never why; the window says no more.
@MainActor
final class AgentWindow {
    private let agent: AgentService
    private let zones: ZoneCatalog

    init(agent: AgentService, zones: ZoneCatalog) {
        self.agent = agent
        self.zones = zones
    }

    /// The agent's state, as the window and the menu show it. The apps found on this Mac and the
    /// repository are the window's to fill in.
    func state() -> WindowInput03 {
        let loop = agent.agent
        var input = WindowInput03(protection: agent.snapshot, helper: loop.helper, client: loop.client, dnsFakeIP: loop.dnsFakeIP,
                                  exitEvidence: loop.exitEvidence, agentFixes: agent.state.fixes.status, environment: agent.environment,
                                  selfTest: AgentWindow.selfTest(agent.selfTest, verdicts: agent.selfTestVerdicts),
                                  migrationNotes: agent.state.migrationNotes, zones: zones, version: agent.version, language: agent.language,
                                  userHome: NSHomeDirectory(), now: Date().timeIntervalSince1970)
        // 0.4.0: the updater as it stands, the user's switches, and how old the two checks are
        // (on the clock of `now`), so that opening the Check page runs only what is stale.
        input.update = agent.updates?.view() ?? UpdateView()
        input.automation = agent.state.automation
        input.selfTestAt = agent.selfTestAt
        input.environmentAt = agent.environmentAt
        // 0.4.2: "Restore Background Job" only where its click could work.
        input.jobRestorable = agent.agentJobRestorable
        // 0.4.3: the country the region format was last set for, named in Settings.
        input.regionCountry = agent.state.fixes.regionCountry
        // 0.4.4: the appearance chosen in Settings, and the VPN location's country the leak test
        // compares with (in memory only; the window shows the comparison, never the code).
        input.appearance = agent.state.display.appearance
        input.exitCountry = agent.exitCountry
        // 0.4.4: the system DNS fix's row. "Restored" only after the agent saw it in effect while it
        // ran (`ProtectionAgent.dnsFollowRow`, in memory). The helper is installed and updated with
        // the app it came in, so the installed version is the helper's as far as the agent can
        // read it (`DNSFollow.helperKnowsFix`); a helper an update rolled back refuses the fix it
        // does not know, and the window says the request was refused.
        input.dnsFollowDropped = loop.dnsFollowRow.dropped
        input.helperKnowsDNSFollow = DNSFollow.helperKnowsFix(version: agent.version)
        // 0.4.5: the fixes of a later version are offered only to a helper that knows them (the
        // installed version is the helper's as far as the agent can read it), and the Overview's
        // offer to turn the new fixes on stays away once declined.
        input.helperVersion = agent.version
        input.newFixesDeclined = agent.state.newFixesDeclined
        // 0.4.6: Chrome's remembered country is reset only while Chrome is closed.
        input.chromeRunning = AgentWindow.chromeRunning()
        return input
    }

    /// Chrome's bundle identifier: it writes its Local State when it quits (`BrowserPrefs`).
    static let chromeBundleID = "com.google.Chrome"

    /// Whether Chrome runs in this user's session, as LaunchServices lists it.
    static func chromeRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: chromeBundleID).isEmpty
    }

    /// The self-test as the window shows it. The helper's verdicts come in its answer to the
    /// self-test (`HelperStatus.selfTest`, check name → verdict), which the agent keeps
    /// (`AgentService.selfTestVerdicts`: the next heartbeat's status may not carry them); an
    /// answer without them is a result the agent cannot read.
    static func selfTest(_ run: AgentSelfTestRun, verdicts: [String: String]) -> SelfTestState {
        switch run {
        case .never: return .never
        case .running: return .running
        case .failed: return .failed
        case .answered:
            var results: [SelfTestCheck: SelfTestVerdict] = [:]
            for (name, word) in verdicts {
                guard let check = SelfTestCheck(rawValue: name), let verdict = SelfTestVerdict(rawValue: word) else { continue }
                results[check] = verdict
            }
            return results.isEmpty ? .failed : .finished(SelfTestReport(results: results))
        }
    }

    /// Carries out what a click asks of the agent; `answer` runs once, on the main thread.
    func perform(_ effect: WindowEffect, answer: @escaping @MainActor (WindowAnswer) -> Void) {
        func reply(_ value: WindowAnswer) { MainActor.assumeIsolated { answer(value) } }
        switch effect {
        case .adminRequest(let request):
            // 0.4.6: Chrome's country reset is refused here while Chrome runs (the window offered
            // it while Chrome was closed; it may have opened since); the helper looks again.
            if case .resetBrowserCountry = request, AgentWindow.chromeRunning() { return answer(.refused) }
            agent.admin(request) { helperReply in
                switch helperReply {
                case .accepted?, .status?: reply(.done)
                // Forgetting networks (0.4.5) answers its counts.
                case .forgotten(let removed, let failed)?: reply(.forgotten(removed: removed, failed: failed))
                // An update's answer is no answer to this request, nor is a list.
                case .refused?, .update?, .savedWiFi?: reply(.refused)
                case .needsAdmin?: reply(.notAuthorized)
                case nil: reply(.unreachable)
                }
            }
        case .listSavedWiFi:
            // 0.4.5: the names go to the window's forget list only (in memory, never logged).
            agent.listSavedWiFi { networks in reply(networks.map { .savedWiFi($0) } ?? .unreachable) }
        case .runSelfTest:
            agent.runSelfTest { answered in reply(answered ? .done : .unreachable) }
        case .checkExit:
            agent.checkExit()
            answer(.done)
        case .checkAgentJob:
            // 0.4.1: launchd's job is looked at with the agent's next step, not from inside this click.
            agent.checkAgentJobAgain()
            answer(.done)
        case .restoreAgentJob:
            // 0.4.2: launchd asked, the file written and loaded, and launchd asked again, within
            // this click (each launchctl is given up after ten seconds); the job is looked at again
            // with the agent's next step. The answer says what launchd did (`restoreAnswer`).
            answer(WindowModel.restoreAnswer(agent.restoreAgentJob()))
        case .relaunch(let apps):
            agent.relaunch(apps) { done in reply(done ? .done : .refused) }
        case .dismissMigrationNotes:
            agent.dismissMigrationNotes()
            answer(.done)
        case .service(let command):
            agent.perform(command) { code, output in reply(.text(exitCode: code, output: output)) }
        case .setAutomation(let settings):
            agent.setAutomation(settings)
            answer(.done)
        case .declineNewFixes:
            // 0.4.5: "Not Now" on the Overview's offer, kept in agent.json.
            agent.declineNewFixes()
            answer(.done)
        case .setAppearance(let appearance):
            // Kept in agent.json; the agent's onChange has the app take it on (AppDelegate.applyAppearance).
            agent.setAppearance(appearance)
            answer(.done)
        case .setUpdateMode(let mode):
            agent.updates?.setMode(mode)
            answer(.done)
        case .update(let verb, let offTunnelConfirmed):
            guard let updates = agent.updates else { return answer(WindowModel.updateAnswer(.noChannel, language: agent.language)) }
            answer(WindowModel.updateAnswer(updates.request(verb, offTunnelConfirmed: offTunnelConfirmed), language: agent.language))
        case .connectClient(let clientID):
            // The VPN's own tool, its fixed "connect" and nothing else (`DaemonVPNRunner.connect`),
            // off the main thread. The client is read again at the loop's next read (every few
            // seconds), and the tunnel coming up is a change of the network the agent hears of.
            let agent = self.agent
            DispatchQueue.global(qos: .userInitiated).async {
                let done = DaemonVPNRunner.connect(clientID: clientID)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        agent.wake()
                        answer(done ? .done : .refused)
                    }
                }
            }
        case .copy, .copyTransient, .openURL, .openSettings, .openApp, .pickApp, .showAbout:
            // The window's own: it never hands these on.
            answer(.done)
        }
    }
}
