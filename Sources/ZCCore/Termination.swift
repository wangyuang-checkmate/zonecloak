import Foundation

/// How the app answers the system's question "may this process end now?".
///
/// The question arrives when somebody quits the app the way the system does it (Activity
/// Monitor, a logout). The app may answer "now" or "later", and after "later" it owes a reply.
/// What it must not do is give that reply, or ask to be ended, while the question is still
/// being answered: the documented order is answer first, reply afterwards. The service ends
/// things in its own time, sometimes inside the very call that asks it to, so the three facts
/// that decide the order are kept here, in one place that can be tested without the system.
public struct TerminationGate: Equatable, Sendable {
    public enum Answer: Equatable, Sendable {
        case now
        case later
        /// Cancel the system's request to end the app because the service could not safely quit.
        case cancel
    }

    /// What the app has to ask of the system when the service says that the process may end.
    public enum Ending: Equatable, Sendable {
        /// Nothing: the question that is being answered right now gets "now".
        case nothing
        /// The reply that an earlier "later" left owing.
        case reply
        /// The reply that an earlier "later" left owing, declined.
        case refuse
        /// Ask to be ended; the question will come and get "now".
        case terminate
    }

    /// Everything is on disk and every answer is written.
    public private(set) var mayTerminate = false
    /// The question was answered "later"; a reply is owed.
    public private(set) var replyOwed = false
    /// The question is being answered at this moment.
    public private(set) var deciding = false
    /// A refusal arrived while the synchronous `applicationShouldTerminate` call was still open.
    private var refusalPending = false

    public init() {}

    /// The question arrived. Call first, whatever the answer will be.
    public mutating func beginDeciding() {
        deciding = true
    }

    /// The service says that the process may end.
    public mutating func finished() -> Ending {
        mayTerminate = true
        refusalPending = false
        if deciding { return .nothing }
        if replyOwed {
            replyOwed = false
            return .reply
        }
        return .terminate
    }

    /// The service could not safely finish quitting. During the original system callback, defer
    /// the decision until `decide`; after returning `.later`, answer the outstanding request now.
    public mutating func refuse() -> Ending {
        guard !mayTerminate else { return .nothing }
        if deciding {
            refusalPending = true
            return .nothing
        }
        if replyOwed {
            replyOwed = false
            return .refuse
        }
        return .nothing
    }

    /// The answer to the question. `quitFinished` is whether the service has finished quitting
    /// by now, also when it could not say so itself (it keeps that back while requests of one
    /// look at the inbox are being answered, and the question can arrive in the middle of one).
    public mutating func decide(quitFinished: Bool) -> Answer {
        deciding = false
        if mayTerminate || quitFinished {
            mayTerminate = true
            refusalPending = false
            return .now
        }
        if refusalPending {
            refusalPending = false
            return .cancel
        }
        replyOwed = true
        return .later
    }
}
