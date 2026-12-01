import Foundation
import ZCMac

/// `zonecloak probe-coalitions`: for experiment W1. One JSON line per process: pid, parent,
/// owner, kernel name, resource and jetsam coalition, and the responsible pid when the system
/// library answers it.
enum ProbeCoalitions {
    static func run(_ arguments: [String]) -> Never {
        guard arguments.count == 1 else {
            FileHandle.standardError.write(Data("usage: zonecloak probe-coalitions\n".utf8))
            exit(2)
        }
        for pid in ProcessCoalitions.allPids() {
            var line: [String: Any] = ["pid": Int(pid), "name": ProcessCoalitions.name(pid: pid)]
            if let facts = ProcessCoalitions.parentAndOwner(pid: pid) {
                line["ppid"] = Int(facts.parent)
                line["uid"] = Int(facts.uid)
            }
            if let ids = ProcessCoalitions.ids(pid: pid) {
                line["resource"] = String(ids.resource)
                line["jetsam"] = String(ids.jetsam)
            }
            line["responsible"] = ProcessCoalitions.responsiblePid(pid).map { Int($0) as Any } ?? NSNull()
            if let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) {
                FileHandle.standardOutput.write(data)
                FileHandle.standardOutput.write(Data("\n".utf8))
            }
        }
        exit(0)
    }
}
