import Foundation
import ZCCore
import ZCMac

/// `zonecloak probe-client`: for the test scripts (experiment K1). Finds the VPN client's control
/// interface the way 0.3.0 will and prints what it found as one JSON object: which clients run,
/// how each interface was found, and what the one that answered says. Never a path, a port, a
/// secret or a node's name. Answered by this process itself; the app is not involved.
enum ProbeClient {
    static func run(_ arguments: [String]) -> Never {
        guard arguments.count == 1 else {
            FileHandle.standardError.write(Data("usage: zonecloak probe-client\n".utf8))
            exit(2)
        }
        let (_, candidates, observation) = ClientFacts.observe()
        var out: [String: Any] = [
            "running": observation.running,
            "candidates": candidates.map { candidate -> [String: Any] in
                var entry: [String: Any] = [
                    "client": candidate.clientID ?? NSNull(),
                    "source": candidate.source.rawValue,
                    "dialect": candidate.endpoint.dialect.rawValue,
                    "secret": !candidate.endpoint.secret.isEmpty,
                ]
                switch candidate.endpoint.address {
                case .unix: entry["kind"] = "unix"
                case .tcp: entry["kind"] = "tcp"
                }
                return entry
            },
        ]
        switch observation.status {
        case .noInterface: out["status"] = "none"
        case .locked: out["status"] = "locked"
        case .conflicting: out["status"] = "conflicting"
        case .read(let state, let core, let clientID, let source):
            out["status"] = "read"
            out["core"] = core.rawValue
            out["client"] = clientID ?? NSNull()
            out["source"] = source.rawValue
            out["mode"] = state.mode.rawValue
            out["tun"] = state.tunEnabled.map { $0 as Any } ?? NSNull()
            out["tunDevice"] = state.tunDevice ?? NSNull()
            out["node"] = state.globalEndsDirect ? "direct" : state.globalNode == nil ? "unknown" : "resolved"
        }
        let data = (try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])) ?? Data("{}".utf8)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
        exit(0)
    }
}
