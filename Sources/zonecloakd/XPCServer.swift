import Foundation
import ZCCore

/// The whole interface between the agent and the helper: one call, JSON in and JSON out
/// (`HelperRequest` / `HelperReply`, every field checked in ZCCore). The Objective-C name is fixed
/// (`HelperNames.xpcProtocolName`), so that the agent can declare the same protocol in its own
/// module: `@objc(DevLumenHelperProtocol) protocol … { func send(_ request: Data, withReply reply:
/// @escaping (Data) -> Void) }`.
@objc(DevLumenHelperProtocol)
protocol HelperXPCProtocol {
    func send(_ request: Data, withReply reply: @escaping (Data) -> Void)
}

/// The listener (spec v2 §3, measured in H1):
/// - `NSXPCListener(machServiceName:)` for the name the launch daemon's plist advertises; the
///   agent looks it up with `.privileged`, so only a job in the system domain can hold the name;
/// - the listener's code requirement is the agent's cdhash, as the installer pinned it
///   (`cdhash H"<pin>"`), set before it resumes, and the same on each connection; a new pin takes a
///   restart (H1-5: a running listener does not take a new requirement);
/// - a connection is accepted only from the user the helper serves (the owner recorded at
///   install), checked again at every call;
/// - nothing else is checked per connection (NSXPC gives no audit token): the agent's inputs are
///   treated as hostile, and HelperPolicy alone decides what is taken.
final class XPCServer: NSObject, NSXPCListenerDelegate {
    private let listener: NSXPCListener
    private let requirement: String
    private let owner: uid_t
    private unowned let helper: Helper

    init(helper: Helper, pin: String, owner: uid_t) {
        self.helper = helper
        self.owner = owner
        // Built from 40 checked hexadecimal digits: it can never be malformed.
        requirement = "cdhash H\"\(pin)\""
        listener = NSXPCListener(machServiceName: HelperNames.machService)
        super.init()
        listener.setConnectionCodeSigningRequirement(requirement)
        listener.delegate = self
        listener.resume()
        helper.log.write("listening")
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == owner else {
            helper.log.write("refused a connection of another user")
            return false
        }
        connection.setCodeSigningRequirement(requirement)
        connection.exportedInterface = NSXPCInterface(with: HelperXPCProtocol.self)
        connection.exportedObject = HelperXPCService(helper: helper, owner: owner)
        connection.resume()
        return true
    }
}

/// The exported object: hands each request to the helper's core queue.
final class HelperXPCService: NSObject, HelperXPCProtocol {
    private unowned let helper: Helper
    private let owner: uid_t

    init(helper: Helper, owner: uid_t) {
        self.helper = helper
        self.owner = owner
        super.init()
    }

    func send(_ request: Data, withReply reply: @escaping (Data) -> Void) {
        let connection = NSXPCConnection.current()
        // The user was checked when the connection was accepted; once more at the call.
        guard connection?.effectiveUserIdentifier == owner else {
            connection?.invalidate()
            return
        }
        helper.handle(request, reply: reply)
    }
}
