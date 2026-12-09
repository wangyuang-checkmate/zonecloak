import Foundation

// Check Now, visibly (0.4.4). Until 0.4.3 a click on Check Now, in the menu or on the Overview,
// changed nothing anyone could see: a check of a stable exit leaves the status confirmed, a check
// under way was no part of what the agent shows, and a click while the agent may not measure did
// nothing at all. Now:
//
// - From the click until that check (or the one it merged into) has its answer, the agent shows a
//   check by hand (`ManualExitCheck.running`, carried in `ProtectionSnapshot.manualCheck`): the
//   Overview's VPN location row says "Checking…" with its button held, the menu has a disabled
//   "Checking…" in place of Check Now, and the menu-bar glyph is the busy one.
// - The answer is the helper's word on the exit when the check proposed a new one, and the check's
//   own conclusion otherwise (`ProtectionAgent`). Each answer is told once, as a notification, past
//   the limit per kind (`NotificationPolicy`), and quiet as the others are.
// - A click that cannot start a check says why (`CheckNowBlock`), in the window's own words: the
//   agent counts it, the window shows the reason on the Overview, and the menu opens the Overview
//   (`MenuModel.checkNowOutcome`).
//
// Nothing here names a zone, a city, an address or a node.

/// Why a check by hand cannot start now: the agent may not measure the VPN location
/// (`ExitFollow.requestsAllowed` with the helper's word on the path).
public enum CheckNowBlock: Equatable, Sendable {
    /// This copy is not installed: it has no helper and measures nothing.
    case notInstalled
    /// The helper does not answer.
    case helperSilent
    /// Protection is switched off.
    case protectionOff
    /// The user's session is ending.
    case sessionEnding
    /// The helper's lock names a reason about where traffic leaves this Mac: the first of them.
    case path(LockReason)
    /// The VPN client is not in global mode, or its global group ends in DIRECT.
    case clientNotGlobal

    /// The words for it: one of the window's own short reasons, never a value.
    public var reasonKey: StringKey {
        switch self {
        case .notInstalled: return .menuHeadNotInstalled
        case .helperSilent: return .exHelperSilent
        case .protectionOff: return .menuHeadOff
        case .sessionEnding: return .menuHeadSessionEnding
        case .path(let reason): return Page.reasonKey(reason)
        case .clientNotGlobal: return .rClientNotGlobal
        }
    }

    /// Why a check cannot start, by what the window is built from; `nil` when one can.
    public static func of(_ protection: ProtectionSnapshot, client: ClientObservation?) -> CheckNowBlock? {
        if protection.helperInstalled == false { return .notInstalled }
        if !protection.helperReachable { return .helperSilent }
        if !protection.enabled { return .protectionOff }
        if protection.sessionEnding || protection.agentSessionEnding { return .sessionEnding }
        if let reason = protection.reasons.first(where: { $0.kind == .network })?.reasons.first { return .path(reason) }
        if !ExitFollow.requestsAllowed(pathClear: true, client: client) { return .clientNotGlobal }
        return nil
    }
}

/// What a click on Check Now comes to, for the caller that decides what to show with it.
public enum CheckNowOutcome: Equatable, Sendable {
    /// The agent measures now (or as soon as the gap after the last check allows).
    case started
    /// No check can start: the window opens at the Overview, which says why.
    case cannotNow(CheckNowBlock)
}

/// A check of the VPN location the user asked for, as the agent shows it. In memory only: a new
/// run of the agent counts from zero.
public struct ManualExitCheck: Equatable, Sendable {
    /// From the click until that check, or the one it merged into, has its answer.
    public var running: Bool
    /// How many checks the user asked for have had their answer: a new number is a new answer
    /// (`NotificationPolicy` tells each once).
    public var answered: Int
    /// How many clicks could not start a check, and why the last one could not.
    public var cannotNow: Int
    public var cannotNowBecause: CheckNowBlock?
    /// The last answer came from requests stopping under the check, not from a check that
    /// concluded: why they stopped (`ExitFollowState.manualCheckCutShort`). Nothing was verified
    /// then, whatever the helper last said. `nil` for an answer a concluded check gave, and from a
    /// click that starts a check until its answer.
    public var cutShortBecause: CheckNowBlock?

    public init(running: Bool = false, answered: Int = 0, cannotNow: Int = 0, cannotNowBecause: CheckNowBlock? = nil,
                cutShortBecause: CheckNowBlock? = nil) {
        self.running = running
        self.answered = answered
        self.cannotNow = cannotNow
        self.cannotNowBecause = cannotNowBecause
        self.cutShortBecause = cutShortBecause
    }
}

/// What the answer to a check by hand says, as the window shows the VPN location at that moment.
public enum ManualCheckVerdict: Equatable, Sendable {
    /// The helper confirmed the exit: the system time zone is the exit's.
    case verified
    /// Not verified, with the window's own short reason why (never a value).
    case notVerified(StringKey)
}

extension MenuModel {
    /// What a click on Check Now comes to (0.4.4): `.cannotNow` when the agent may not measure,
    /// and the caller then opens the window at the Overview, which says why; the click still goes
    /// to the agent, which counts it.
    public static func checkNowOutcome(_ input: WindowInput03) -> CheckNowOutcome {
        CheckNowBlock.of(input.protection, client: input.client).map { .cannotNow($0) } ?? .started
    }
}
