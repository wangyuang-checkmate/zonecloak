import Foundation
import ZCCore
import ZCMac

/// `zonecloak probe-listening PORT...`: for the test scripts. Says, for each port on 127.0.0.1,
/// what the environment check would conclude about a system proxy there, and how it found out.
/// Answered by this process itself; the app is not involved.
enum ProbeListening {
    static func run(_ arguments: [String]) -> Never {
        let ports = arguments.dropFirst().compactMap { Int($0) }.filter { (1...65_535).contains($0) }
        guard !ports.isEmpty, ports.count == arguments.count - 1, ports.count <= 8 else {
            FileHandle.standardError.write(Data("usage: zonecloak probe-listening PORT...\n".utf8))
            exit(2)
        }
        let found = EnvironmentProbe.listeningCheck()
        for port in ports {
            let open = found.check(EnvironmentParse.ProxyEntry(host: "127.0.0.1", port: port))
            print("\(port) \(open ? "listening" : "closed") (\(found.method))")
        }
        exit(0)
    }
}
