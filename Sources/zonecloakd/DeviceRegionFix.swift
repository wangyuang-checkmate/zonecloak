import Darwin
import Foundation
import IOKit
import ZCCore

/// What one look of the region fix read, off the core queue.
struct DeviceRegionFacts {
    /// The kext is in the app (`DeviceRegion.bundledPath`).
    var bundled: Bool
    /// The kext is in /Library/Extensions.
    var installed: Bool
    /// The kext's service is in the registry (it matched the platform device).
    var loaded: Bool
    /// The platform device was found: `current` is its region-info.
    var readable: Bool
    var current: String?
}

/// The region the Mac reports following the VPN's exit (0.4.5, opt-in, `DeviceRegion`): any app
/// can read the I/O registry's region-info of the platform device, the region the Mac was made
/// for, and with it the country it was sold in. With SIP off, the kext of the app's
/// (kext/ZoneCloakRegion, `dev.lumen.region`) sets it to the region of the exit's country when
/// root asks it to, and writes back what it found when root asks that, or when it stops.
///
/// A look reads the facts (files, the registry; no tool is run for them), decides on the core
/// queue (`DeviceRegion.decide`: what to record first, what to do), saves the record before any
/// change, then carries out the steps on the fixes queue: the kext installed from the app
/// (ditto, root:wheel, codesign --verify), loaded (`kmutil load -p`), the values set
/// (`IORegistryEntrySetCFProperties`), put back, the kext unloaded and removed. A look goes on
/// until a decision has no step left, at most a few rounds.
///
/// It looks after every reading of the environment, when an administrator chooses the fixes,
/// and at `restore-all`. A stop puts nothing back: the kext keeps the exit's region, and a kext
/// that is unloaded writes back what it found by itself; nothing of it can cut the Mac off.
///
/// [unverified] Everything here that touches the system (the kext's load and its words, the
/// registry write from root, region-info read back, eligibilityd taking up a new region) is
/// checked on the runners only (ci/z3.sh), which run with SIP off.
///
/// The log has labels only: never a region, a country or a zone.
extension Helper {
    /// Whether there is anything to look at: the fix is wanted, or something of it is on record.
    var deviceRegionConcerned: Bool {
        fixState.isWanted(.deviceRegionFollowsExit) || record.originals.deviceRegion != nil
    }

    /// One look, on the fixes queue. One asked for while a look is under way follows it.
    func considerDeviceRegion(_ why: String) {
        dispatchPrecondition(condition: .onQueue(core))
        guard mode == .daemon else { return }
        guard deviceRegionConcerned else {
            if fixState.status[.deviceRegionFollowsExit] != nil {
                fixState.status[.deviceRegionFollowsExit] = nil
                saveFixes()
            }
            regionKext = nil
            lastDeviceRegionLine = nil
            return
        }
        guard !deviceRegionRunning else {
            deviceRegionAgain = true
            return
        }
        deviceRegionRunning = true
        fixesQueue.async { [self] in
            let outcome = runDeviceRegionLook(restoring: false)
            core.async {
                self.deviceRegionRunning = false
                self.finishDeviceRegion(outcome)
                if self.deviceRegionAgain {
                    self.deviceRegionAgain = false
                    self.considerDeviceRegion("again")
                }
            }
        }
    }

    /// `restore-all` (the fix is no longer wanted when it is called): the values back, the kext out
    /// unless it was there before, the record forgotten. Completes on the core queue with whether
    /// all of it is back. In the daemon and in `admin` alike.
    func restoreDeviceRegion(completion: @escaping (Bool) -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        guard record.originals.deviceRegion != nil else {
            completion(true)
            return
        }
        fixesQueue.async { [self] in
            let outcome = runDeviceRegionLook(restoring: true)
            core.async {
                self.finishDeviceRegion(outcome)
                completion(!outcome.notBack)
            }
        }
    }

    /// What a look came to.
    struct DeviceRegionOutcome {
        var plan: DeviceRegionPlan
        /// Something of the helper's is still in place (`DeviceRegion.notBack`).
        var notBack: Bool
        /// Labels for the log: what was done.
        var done: [String]
    }

    /// Reads, decides, records and carries out, round after round. On the fixes queue.
    private func runDeviceRegionLook(restoring: Bool) -> DeviceRegionOutcome {
        var done: [String] = []
        var last = DeviceRegionPlan(status: nil, kext: nil)
        var lastInput: DeviceRegionInput?
        for _ in 0..<5 {
            let facts = DeviceRegionFix.read()
            let decided: (plan: DeviceRegionPlan, input: DeviceRegionInput)? = core.sync {
                decideDeviceRegion(facts, restoring: restoring)
            }
            guard let decision = decided else { break }
            let plan = decision.plan
            let input = decision.input
            last = plan
            lastInput = input
            guard !plan.steps.isEmpty else { break }
            var progressed = false
            for step in plan.steps {
                let ok = carryOut(step, facts: facts)
                done.append("\(step) \(ok ? "done" : "failed")")
                progressed = progressed || ok
                if !ok { break }
            }
            // A step that changes nothing ends the look: the next reading tries again.
            if !progressed || plan.steps.contains(where: { if case .set = $0 { return true } else { return false } }) { break }
        }
        let after = DeviceRegionFix.read()
        let notBack: Bool = core.sync {
            guard let input = lastInput else { return false }
            var now = input
            now.installed = after.installed
            now.loaded = after.loaded
            now.readable = after.readable
            now.current = after.current
            now.entry = record.originals.deviceRegion
            return DeviceRegion.notBack(now)
        }
        if case .set? = last.steps.first, let input = lastInput {
            // The set's own reading: applied when it read back.
            let applied = after.readable && DeviceRegion.target(forCountry: input.exitCountry).map { DeviceRegion.normalized(after.current ?? "") == $0.region } == true
            if applied { last.status = .applied }
        }
        return DeviceRegionOutcome(plan: last, notBack: notBack, done: done)
    }

    /// On the core queue: the input from the facts and the record, the decision, and the record
    /// written first (a set is never written whose original, and whose own value, is not on disk).
    private func decideDeviceRegion(_ facts: DeviceRegionFacts, restoring: Bool) -> (plan: DeviceRegionPlan, input: DeviceRegionInput)? {
        dispatchPrecondition(condition: .onQueue(core))
        let wanted = !restoring && fixState.isWanted(.deviceRegionFollowsExit)
        // On an update's probation nothing is installed, loaded or set (review PROBATION-1);
        // `settleUpdate` looks again when it ends.
        let input = DeviceRegionInput(now: now, wanted: wanted, protectionEnabled: record.enabled, bundled: facts.bundled,
                                      installed: facts.installed, loaded: facts.loaded, readable: facts.readable, current: facts.current,
                                      exitCountry: DeviceRegion.country(ofZone: record.acceptedZone, table: DeviceRegionFix.zoneTable),
                                      entry: record.originals.deviceRegion, probation: updateProbation)
        var plan = DeviceRegion.decide(input, memory: deviceRegionMemory)
        if let entry = plan.record {
            let before = record.originals.deviceRegion
            record.originals.deviceRegion = entry
            guard saveRecord() else {
                record.originals.deviceRegion = before
                log.write("device-region: the record could not be saved: nothing is changed")
                plan.steps = []
                return (plan, input)
            }
        }
        return (plan, input)
    }

    /// One step, on the fixes queue.
    private func carryOut(_ step: DeviceRegionStep, facts: DeviceRegionFacts) -> Bool {
        switch step {
        case .install:
            return DeviceRegionFix.install()
        case .load:
            let state = DeviceRegionFix.load()
            let at = now
            core.sync { deviceRegionMemory.noteLoad(state, at: at) }
            log.write("device-region: the kext's load: \(state.rawValue)")
            return state == .loaded
        case .set(let target):
            let written = DeviceRegionFix.write([DeviceRegion.regionKey: target.region, DeviceRegion.countryKey: target.country])
            let readBack = written && DeviceRegionFix.read().current.map(DeviceRegion.normalized) == target.region
            core.sync { deviceRegionMemory.noteSet(readBack: readBack) }
            if readBack { DeviceRegionFix.nudgeReaders() }
            return readBack
        case .restoreValues:
            let written = DeviceRegionFix.write([DeviceRegion.restoreKey: true])
            if written { DeviceRegionFix.nudgeReaders() }
            return written
        case .remove:
            let at = now
            let due: Bool = core.sync {
                guard let tried = regionUnloadTriedAt, at >= tried, at - tried < DeviceRegion.loadRetry else { return true }
                return false
            }
            guard due || !facts.loaded else { return false }
            core.sync { regionUnloadTriedAt = at }
            return DeviceRegionFix.remove(loaded: facts.loaded)
        case .forget:
            return core.sync {
                record.originals.deviceRegion = nil
                return saveRecord()
            }
        }
    }

    /// On the core queue: the fix's status, the kext's state for the status, and a line when it
    /// changed.
    private func finishDeviceRegion(_ outcome: DeviceRegionOutcome) {
        dispatchPrecondition(condition: .onQueue(core))
        let wanted = fixState.isWanted(.deviceRegionFollowsExit)
        let status: FixStatus? = wanted ? outcome.plan.status : nil
        if fixState.status[.deviceRegionFollowsExit] != status {
            fixState.status[.deviceRegionFollowsExit] = status
            saveFixes()
        }
        regionKext = wanted || record.originals.deviceRegion != nil ? outcome.plan.kext : nil
        let line = "device-region: " + (status.map { "\($0)" } ?? "not wanted") + ", kext " + (outcome.plan.kext?.rawValue ?? "none")
            + (outcome.notBack ? ", something is not back" : "")
        if line != lastDeviceRegionLine || !outcome.done.isEmpty {
            log.write(line + (outcome.done.isEmpty ? "" : " (" + outcome.done.joined(separator: ", ") + ")"))
            lastDeviceRegionLine = line
        }
    }
}

/// The system's side of the region fix: files, kmutil, the registry. Blocking: never on the core
/// queue. Nothing a tool prints is logged.
enum DeviceRegionFix {
    /// zone.tab's zone → country, read once.
    static let zoneTable: [String: String] = DeviceRegion.zoneCountries(
        zoneTab: (try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8)) ?? "")

    static func read() -> DeviceRegionFacts {
        let files = FileManager.default
        let region = readRegion()
        return DeviceRegionFacts(bundled: files.fileExists(atPath: DeviceRegion.bundledPath + "/Contents/Info.plist"),
                                 installed: files.fileExists(atPath: DeviceRegion.installedPath + "/Contents/Info.plist"),
                                 loaded: withService { _ in true } ?? false,
                                 readable: region.readable, current: region.current)
    }

    /// The platform device's region-info, as any app reads it.
    static func readRegion() -> (readable: Bool, current: String?) {
        let device = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard device != 0 else { return (false, nil) }
        defer { IOObjectRelease(device) }
        guard let value = IORegistryEntryCreateCFProperty(device, "region-info" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return (true, nil)
        }
        if let data = value as? Data { return (true, DeviceRegion.regionText(Array(data))) }
        if let text = value as? String { return (true, DeviceRegion.regionText(Array(text.utf8))) }
        return (true, nil)
    }

    /// The kext's service, when it is in the registry.
    static func withService<T>(_ body: (io_service_t) -> T) -> T? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(DeviceRegion.serviceClass))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return body(service)
    }

    /// Asks the kext through its properties (it takes them from an administrator's task only:
    /// the helper runs as root).
    static func write(_ properties: [String: Any]) -> Bool {
        withService { service in
            IORegistryEntrySetCFProperties(service, properties as CFDictionary) == KERN_SUCCESS
        } ?? false
    }

    /// The kext from the app into /Library/Extensions: checked in the app (its signature), copied
    /// beside the destination, made root's and nobody else's to change, checked again, and moved
    /// into place.
    static func install() -> Bool {
        let source = DeviceRegion.bundledPath
        let destination = DeviceRegion.installedPath
        let partial = "/Library/Extensions/.ZoneCloakRegion.kext.partial"
        guard Runner.run("/usr/bin/codesign", ["--verify", "--strict", source], timeout: 60).succeeded else { return false }
        try? FileManager.default.removeItem(atPath: partial)
        guard Runner.run("/usr/bin/ditto", [source, partial], timeout: 60).succeeded,
              Runner.run("/usr/sbin/chown", ["-R", "root:wheel", partial], timeout: 30).succeeded,
              Runner.run("/bin/chmod", ["-R", "go-w", partial], timeout: 30).succeeded,
              Runner.run("/usr/bin/codesign", ["--verify", "--strict", partial], timeout: 60).succeeded else {
            try? FileManager.default.removeItem(atPath: partial)
            return false
        }
        try? FileManager.default.removeItem(atPath: destination)
        guard rename(partial, destination) == 0 else {
            try? FileManager.default.removeItem(atPath: partial)
            return false
        }
        return true
    }

    /// `kmutil load -p`, and the service once it matched (a few seconds at most).
    static func load() -> KextState {
        let result = Runner.run("/usr/bin/kmutil", ["load", "-p", DeviceRegion.installedPath], timeout: 120)
        let state = result.timedOut ? .failed : DeviceRegion.loadOutcome(status: result.status, output: result.output + "\n" + result.errors)
        guard state == .loaded else { return state }
        for _ in 0..<20 {
            if withService({ _ in true }) == true { return .loaded }
            usleep(250_000)
        }
        return .failed
    }

    /// The kext unloaded (its stop writes back what it found) and its copy removed.
    static func remove(loaded: Bool) -> Bool {
        if loaded {
            let result = Runner.run("/usr/bin/kmutil", ["unload", "-b", DeviceRegion.bundleID], timeout: 120)
            guard result.succeeded || withService({ _ in true }) == nil else { return false }
        }
        guard FileManager.default.fileExists(atPath: DeviceRegion.installedPath) else { return true }
        return (try? FileManager.default.removeItem(atPath: DeviceRegion.installedPath)) != nil
    }

    /// Best effort: the daemon that decides what a region allows keeps what it read; it is asked to
    /// end, and launchd starts it again on its next request [unverified].
    static func nudgeReaders() {
        _ = Runner.run("/usr/bin/killall", ["-TERM", "eligibilityd"], timeout: 10)
    }
}
