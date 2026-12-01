import Foundation
import ZCMac

/// `zonecloak probe-resolver PORT`: for the test scripts. Lists the processes this process can
/// see listening on PORT (UDP without a peer, TCP listening), as JSON lines: file name, whether it
/// is a known VPN client's core, protocol and local address. Run as root it sees every process;
/// as the user, only the user's own.
enum ProbeResolver {
    static func run(_ arguments: [String]) -> Never {
        guard arguments.count == 2, let port = UInt16(arguments[1]), port > 0 else {
            FileHandle.standardError.write(Data("usage: zonecloak probe-resolver PORT\n".utf8))
            exit(2)
        }
        for listener in SocketOwners.listeners(port: port) {
            let line: [String: Any] = ["name": listener.name, "clientCore": listener.isClientCore,
                                       "udp": listener.udp, "address": listener.address]
            if let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) {
                FileHandle.standardOutput.write(data)
                FileHandle.standardOutput.write(Data("\n".utf8))
            }
        }
        exit(0)
    }
}
