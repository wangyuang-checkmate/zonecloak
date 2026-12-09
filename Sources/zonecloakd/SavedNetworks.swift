import Darwin
import Foundation
import ZCCore

/// The Wi‑Fi networks the Mac keeps (0.4.5, `SavedWiFi`): their names say where the Mac has been,
/// and on recent systems apps can read them. The helper lists them for the agent's window, as root
/// (the known-networks file is root's), and forgets the ones an administrator chose.
///
/// - `listSavedWiFiNetworks`: no administrator; answered only to the agent (the XPC server takes
///   no other peer), never logged but by count.
/// - `forgetWiFiNetworks`: an administrator always. Only names in the helper's own fresh list are
///   removed, one `networksetup -removepreferredwirelessnetwork <device> <name>` each (a fixed path
///   and an argument array: never a shell). The answer is the counts.
///
/// [unverified] The file's shape, networksetup's words and whether a removal reaches the other
/// devices of the person's iCloud Keychain are not seen on the runners (no Wi‑Fi there).
enum SavedNetworks {
    static let networksetup = "/usr/sbin/networksetup"

    /// The Wi‑Fi device ("en0"), from the hardware ports; `nil` when the Mac has none.
    static func wifiDevice() -> String? {
        let result = Runner.run(networksetup, ["-listallhardwareports"], timeout: 20)
        guard result.succeeded else { return nil }
        return SavedWiFi.wifiDevice(hardwarePorts: result.output)
    }

    /// The saved networks, most recently joined first: the known-networks file, else networksetup's
    /// preferred list (names only). Blocking.
    static func list() -> [SavedWiFiNetwork] {
        if let data = RootFiles.read(SavedWiFi.knownNetworksPath) {
            let found = SavedWiFi.parseKnownNetworks(data)
            if !found.isEmpty { return found }
        }
        guard let device = wifiDevice() else { return [] }
        let result = Runner.run(networksetup, ["-listpreferredwirelessnetworks", device], timeout: 20)
        guard result.succeeded else { return [] }
        var seen = Set<String>()
        let names = SavedWiFi.parsePreferred(result.output).filter { seen.insert($0).inserted }
        return Array(names.prefix(SavedWiFi.maxNetworks)).map { SavedWiFiNetwork(name: $0) }
    }

    /// Forgets the names asked for that the fresh list holds; the rest count as failed. Blocking.
    static func forget(_ asked: [String]) -> (removed: Int, failed: Int) {
        let plan = SavedWiFi.toForget(asked, known: list())
        guard !plan.remove.isEmpty else { return (0, plan.unknown) }
        guard let device = wifiDevice() else { return (0, plan.remove.count + plan.unknown) }
        var removed = 0
        for name in plan.remove {
            if Runner.run(networksetup, ["-removepreferredwirelessnetwork", device, name], timeout: 20).succeeded { removed += 1 }
        }
        return (removed, plan.remove.count - removed + plan.unknown)
    }
}

extension Helper {
    /// The agent's list request: answered off the core queue (the tools are blocking).
    func listSavedWiFi(reply: @escaping (Data) -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        fixesQueue.async { [self] in
            let networks = SavedNetworks.list()
            core.async {
                self.log.write("saved Wi-Fi networks listed for the agent: \(networks.count)")
                self.send(.savedWiFi(networks), reply)
            }
        }
    }

    /// An administrator's forget, authorised already.
    func forgetWiFiNetworks(_ names: [String], completion: @escaping (Int, Int) -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        fixesQueue.async { [self] in
            let outcome = SavedNetworks.forget(names)
            core.async {
                self.log.write("saved Wi-Fi networks forgotten: \(outcome.removed), not forgotten: \(outcome.failed)")
                completion(outcome.removed, outcome.failed)
            }
        }
    }
}
