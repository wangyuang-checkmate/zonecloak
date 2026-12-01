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
        return WindowInput03(protection: agent.snapshot, helper: loop.helper, client: loop.client, dnsFakeIP: loop.dnsFakeIP,
                             exitEvidence: loop.exitEvidence, agentFixes: agent.state.fixes.status, environment: agent.environment,
                             selfTest: AgentWindow.selfTest(agent.selfTest, verdicts: agent.selfTestVerdicts),
                             migrationNotes: agent.state.migrationNotes, zones: zones, version: agent.version, language: agent.language,
                             userHome: NSHomeDirectory(), now: Date().timeIntervalSince1970)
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
            agent.admin(request) { helperReply in
                switch helperReply {
                case .accepted?, .status?: reply(.done)
                case .refused?: reply(.refused)
                case .needsAdmin?: reply(.notAuthorized)
                case nil: reply(.unreachable)
                }
            }
        case .runSelfTest:
            agent.runSelfTest { answered in reply(answered ? .done : .unreachable) }
        case .checkExit:
            agent.checkExit()
            answer(.done)
        case .relaunch(let apps):
            agent.relaunch(apps) { done in reply(done ? .done : .refused) }
        case .dismissMigrationNotes:
            agent.dismissMigrationNotes()
            answer(.done)
        case .service(let command):
            agent.perform(command) { code, output in reply(.text(exitCode: code, output: output)) }
        case .copy, .copyTransient, .openURL, .openSettings, .openApp, .pickApp:
            // The window's own: it never hands these on.
            answer(.done)
        }
    }
}
