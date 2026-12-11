import Darwin
import Foundation
import SystemConfiguration
import ZCCore
import ZCMac

// The other changes of 0.4.6 (workstream H), as the helper carries them out: Wi-Fi off while
// protected, the SMB names of the generic name, the browsers' WebRTC policies, the Chrome country
// reset, the take-back at a stop (`StopTakeBack`) and the undo list next to the record. What is
// decided is ZCCore's (`WiFiPower`, `FixPlan`, `BrowserPolicy`, `ChromeCountryReset`,
// `StopTakeBack`, `UndoList`, `HelperExec046`); here: reading as root (and as the user, for the
// user's own preferences), recording before writing, writing with fixed argument lists, reading
// again. The log has labels and counts only: never an interface's name, a computer name, a
// domain's content or a country.
//
// [unverified] Everything in this file runs on macOS only and was written without a Mac at hand.

// MARK: - Reading

/// What a reading of the fixes' facts covers beyond 0.4.5's: only what a fix wanted or on record
/// is about, so that no more processes run than before for a Mac that uses none of it.
struct FixReadingExtras {
    var wifi = false
    var smb = false
    /// The owner's account name, for the browsers' policies (read as the user); `nil`: not read.
    var browserOwner: String?
    var ownerHome: String?
    /// The services' router advertisements (`FixFacts.NetworkService.ipv6RouterAdvertised`).
    var routerAdvertised = false

    static let none = FixReadingExtras()
}

extension FixReading {
    /// Adds the readings of 0.4.6 to `facts`.
    static func read046(into facts: inout FixFacts, extras: FixReadingExtras) {
        if extras.wifi {
            let wifi = wifiReading()
            facts.wifiPower = wifi.power
            facts.wiredUplink = wifi.wired
        }
        if extras.smb { facts.smbNames = smbNames() }
        if let owner = extras.browserOwner {
            facts.browserPolicies = browserPolicies(owner: owner, home: extras.ownerHome ?? "/var/empty")
        }
        if extras.routerAdvertised, let services = facts.networkServices { facts.networkServices = withRouterAdvertisements(services) }
    }

    /// Wi-Fi alone, for its own looks (`considerWiFiPower`) and the stop (with the stop's
    /// deadline for every tool, `StopTakeBack.limit`).
    static func wifiFacts(limit: ToolLimit = .fixed(20)) -> FixFacts {
        var facts = FixFacts(uplinkHasIPv4: false)
        let wifi = wifiReading(limit: limit)
        facts.wifiPower = wifi.power
        facts.wiredUplink = wifi.wired
        return facts
    }

    /// Each Wi-Fi interface's power (`networksetup -listallhardwareports`, `-getairportpower`) and
    /// whether a wired physical service has an IPv4 address and a router (the dynamic store's
    /// state of each enabled service). The wired network is not known when the Wi-Fi interfaces
    /// are not: a Wi-Fi service must never be taken for a wired one. A tool out of `limit`'s time
    /// is not run, and what it reads is not known.
    static func wifiReading(limit: ToolLimit = .fixed(20)) -> (power: [String: Bool]?, wired: Bool?) {
        var listed: String?
        if let t = limit.next() {
            let ports = Runner.run("/usr/sbin/networksetup", ["-listallhardwareports"], timeout: t)
            listed = ports.succeeded ? ports.output : nil
        }
        let power = HelperExec046.wifiPower(hardwarePorts: listed) { interface in
            guard let t = limit.next() else { return nil }
            let result = Runner.run("/usr/sbin/networksetup", ["-getairportpower", interface], timeout: t)
            return result.succeeded ? result.output : nil
        }
        guard let ports = listed, let store = LANReading.store(), let services = LANReading.orderedServices() else { return (power, nil) }
        let wifi = Set(WiFiPower.interfaces(hardwarePorts: ports))
        let uplinks = services.map { service -> HelperExec046.UplinkService in
            let state = LANReading.value(store, "State:/Network/Service/\(service.id)/IPv4")
            return HelperExec046.UplinkService(device: service.device, physical: EnvironmentParse.path(ofInterface: service.device) == .physical,
                                               wifi: wifi.contains(service.device), ipv4Addresses: (state?["Addresses"] as? [String])?.count ?? 0,
                                               router: (state?["Router"] as? String) != nil)
        }
        return (power, HelperExec046.wiredUplink(uplinks))
    }

    /// The SMB server's names (`defaults read` of the two keys, as root); `nil` unless both read
    /// (a read out of `limit`'s time is not made).
    static func smbNames(limit: ToolLimit = .fixed(10)) -> FixFacts.SMBNames? {
        func read(_ key: String) -> FixValue? {
            guard let t = limit.next() else { return nil }
            let result = Runner.run("/usr/bin/defaults", ["read", HelperFixes.smbServerPreferences, key], timeout: t)
            return result.timedOut ? nil : HelperExec046.defaultsString(status: result.status, output: result.output, errors: result.errors)
        }
        return HelperExec046.smbNames(netBIOSName: read("NetBIOSName"), serverDescription: read("ServerDescription"))
    }

    /// Each physical service with IPv6 read, with whether a router advertisement holds for it: the
    /// router of its IPv6 state, or an IPv6 server in its DNS state (`HelperExec046.routerAdvertised`).
    /// Services are matched by name to the network preferences' (`LANReading.orderedServices`);
    /// one that does not match is not read (`nil`).
    static func withRouterAdvertisements(_ services: [FixFacts.NetworkService]) -> [FixFacts.NetworkService] {
        let store = LANReading.store()
        let known = LANReading.orderedServices() ?? []
        return services.map { service in
            guard service.physical, service.ipv6 != nil else { return service }
            var out = service
            guard let id = known.first(where: { $0.name == service.name })?.id else { return out }
            let ipv6 = store.flatMap { LANReading.value($0, "State:/Network/Service/\(id)/IPv6") }
            let dns = store.flatMap { LANReading.value($0, "State:/Network/Service/\(id)/DNS") }
            out.ipv6RouterAdvertised = HelperExec046.routerAdvertised(storeRead: store != nil, ipv6Router: ipv6?["Router"] as? String,
                                                                      dnsServers: dns?["ServerAddresses"] as? [String])
            return out
        }
    }

    // MARK: The browsers' policies

    /// What the WebRTC fix is about: the browsers installed, Firefox's policy layers above the
    /// user's, and the user-level values of the keys it writes, read as the owner
    /// (`defaults export`, HOME the owner's). The mode is strict: the helper has no word of the
    /// user's on a TUN client.
    static func browserPolicies(owner: String, home: String, limit: ToolLimit = .fixed(20)) -> FixFacts.BrowserPolicies {
        var installed: Set<HardenedBrowser> = []
        for browser in BrowserPolicy.browsers where isInstalled(browser, home: home) { installed.insert(browser) }
        var domains: [String: [String: PlistValue]?] = [:]
        for domain in Set(BrowserPolicy.keysToRead.map(\.domain)) { domains[domain] = exportDomain(domain, owner: owner, limit: limit) }
        return FixFacts.BrowserPolicies(installed: installed, firefoxLayers: firefoxLayers(owner: owner),
                                        values: HelperExec046.policyValues(domains: domains), mode: .strict)
    }

    /// A browser's app in /Applications or the owner's ~/Applications, by its bundle's identifier.
    static func isInstalled(_ browser: HardenedBrowser, home: String) -> Bool {
        let name: String
        switch browser {
        case .chrome: name = "Google Chrome.app"
        case .firefox: name = "Firefox.app"
        case .edge: name = "Microsoft Edge.app"
        }
        return ["/Applications/" + name, home + "/Applications/" + name].contains { path in
            RootFiles.bundleInfo(path).identifier == browser.bundleID
        }
    }

    /// One domain of the owner's preferences: the keys the fix reads, as values the fix knows;
    /// `nil` when it cannot be read, or one of those keys holds a value of another kind (a date,
    /// data): nothing of the domain is then taken for absent. A domain that does not exist is
    /// empty. [需核实: `defaults export` of a domain that does not exist; where it fails, `defaults
    /// read` saying "does not exist" is taken for an empty one]. Not read when out of `limit`'s time.
    static func exportDomain(_ domain: String, owner: String, limit: ToolLimit = .fixed(20)) -> [String: PlistValue]? {
        guard let arguments = HelperExec046.exportArguments(domain: domain, owner: owner), let t = limit.next() else { return nil }
        let exported = Runner.run("/usr/bin/sudo", arguments, timeout: t)
        if exported.succeeded, let data = exported.output.data(using: .utf8),
           let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let dictionary = object as? [String: Any] {
            var out: [String: PlistValue] = [:]
            for key in BrowserPolicy.keysToRead where key.domain == domain {
                guard let value = dictionary[key.key] else { continue }
                guard let converted = PlistConvert.value(value) else { return nil }
                out[key.key] = converted
            }
            return out
        }
        guard let again = limit.next() else { return nil }
        let read = Runner.run("/usr/bin/sudo", ["-H", "-u", owner, "/usr/bin/defaults", "read", domain], timeout: again)
        if !read.timedOut, read.status > 0, read.errors.contains("does not exist") { return [:] }
        return nil
    }

    /// Firefox's policy layers above the user's: the system's (/Library/Preferences) and the
    /// managed ones (/Library/Managed Preferences, the device's, then the owner's over them).
    /// `nil` when a file that is there cannot be read.
    static func firefoxLayers(owner: String) -> FirefoxPolicyLayers? {
        let file = HardenedBrowser.firefox.domain + ".plist"
        guard let system = layerFile("/Library/Preferences/" + file),
              let device = layerFile("/Library/Managed Preferences/" + file),
              let user = layerFile("/Library/Managed Preferences/" + owner + "/" + file) else { return nil }
        let managed = device.merging(user) { _, mine in mine }
        func pick(_ found: [String: PlistValue]) -> [String: PlistValue] { found.filter { Adapters.firefoxLayerKeys.contains($0.key) } }
        return FirefoxPolicyLayers(system: pick(system), managed: pick(managed))
    }

    /// One layer's file: `[:]` when it is not there, `nil` when it cannot be read (a link, too
    /// large, no property list, a value of the keys that matter of a kind not known).
    private static func layerFile(_ path: String) -> [String: PlistValue]? {
        var info = Darwin.stat()
        if lstat(path, &info) != 0 { return errno == ENOENT ? [:] : nil }
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= off_t(RootFiles.maxBytes),
              let data = RootFiles.readAll(descriptor, limit: RootFiles.maxBytes),
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = object as? [String: Any] else { return nil }
        var out: [String: PlistValue] = [:]
        for key in Adapters.firefoxLayerKeys {
            guard let value = dictionary[key] else { continue }
            guard let converted = PlistConvert.value(value) else { return nil }
            out[key] = converted
        }
        return out
    }

    /// One step of the fixes: a browser policy as the owner (`BrowserPolicy.command`, `HelperFixes`
    /// has none for it), everything else as `HelperFixes.command` says. Out of `limit`'s time: not
    /// made (false).
    static func execute046(_ step: FixStep, owner: String?, log: HelperLog, limit: ToolLimit = .fixed(30)) -> Bool {
        if case .browserPolicy = step.target {
            guard let owner = owner, let command = BrowserPolicy.command(for: step, owner: owner), let t = limit.next() else { return false }
            return execute(command, log: log, timeout: t)
        }
        guard let command = HelperFixes.command(for: step), let t = limit.next() else { return false }
        return execute(command, log: log, timeout: t)
    }
}

/// Foundation's property list objects as `PlistValue`; `nil` for a kind it has none for (data,
/// a date).
enum PlistConvert {
    static func value(_ object: Any) -> PlistValue? {
        if let text = object as? String { return .string(text) }
        if let number = object as? NSNumber {
            if CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            if CFNumberIsFloatType(number as CFNumber) { return .double(number.doubleValue) }
            return .int(number.intValue)
        }
        if let list = object as? [Any] {
            var out: [PlistValue] = []
            for item in list {
                guard let value = value(item) else { return nil }
                out.append(value)
            }
            return .array(out)
        }
        if let dictionary = object as? [String: Any] {
            var out: [String: PlistValue] = [:]
            for (key, item) in dictionary {
                guard let value = value(item) else { return nil }
                out[key] = value
            }
            return .dict(out)
        }
        return nil
    }
}

/// The app's hidden `browser-prefs` subcommand, run as the owner (Chrome's Local State is a file
/// of the user's: root never edits it).
enum BrowserPrefsCall {
    /// Whether Chrome runs as the owner (`HelperExec046.chromeRunning`); `nil` when not known. A
    /// process whose path cannot be read because it is gone by now, or a zombie (it runs nothing:
    /// `ProcessTable.runState`), is left out, as the app's `browser-prefs` leaves it out: one that
    /// vanished never blocks the reset or its restore. A live one whose path cannot be read might
    /// be Chrome.
    static func chromeRunning(owner: uid_t) -> Bool? {
        guard let table = ProcessTable.list() else { return nil }
        let processes = table.filter { $0.uid == owner }.map { process -> (uid: UInt32, path: String?, gone: Bool) in
            let path = ProcessTable.path(process.pid)
            var gone = false
            if path == nil {
                if let state = ProcessTable.runState(process.pid) {
                    // Another process under the same pid since the table: the one listed is gone.
                    let reused = process.start.isFinite && state.start != process.start
                    gone = state.status == ProcessTable.zombie || reused
                } else {
                    gone = true
                }
            }
            return (uid: UInt32(process.uid), path: path, gone: gone)
        }
        return HelperExec046.chromeRunning(processes: processes, owner: UInt32(owner))
    }

    /// One action; `nil` when it could not be run or its answer does not read. The app's binary
    /// must be root's, no link and not writable by others: the helper starts it.
    static func run(_ action: BrowserPrefsAction, values: [String: ChromeCountryValue] = [:], owner: String,
                    limit: ToolLimit = .fixed(20)) -> BrowserPrefsResponse? {
        guard let timeout = limit.next(), let arguments = HelperExec046.browserPrefsArguments(action: action, owner: owner),
              let binary = RootFiles.ownership(HelperNames.appExecutable), binary.uid == 0, !binary.isSymbolicLink,
              (binary.mode & 0o022) == 0 else { return nil }
        let request = BrowserPrefsRequest(action: action, values: values)
        let result = Runner.run("/usr/bin/sudo", arguments, timeout: timeout, input: Data(request.encoded()))
        guard !result.timedOut else { return nil }
        return HelperExec046.browserPrefsResponse(output: result.output)
    }
}

// MARK: - The helper's side

extension Helper {
    /// The owner's account name; `nil` without an owner, or for one that cannot be found.
    static func accountName(of uid: uid_t) -> String? {
        guard uid != 0, let entry = getpwuid(uid), let name = entry.pointee.pw_name else { return nil }
        return String(cString: name)
    }

    /// What the fixes' readings cover beyond 0.4.5's, as the fixes and the record stand. On the
    /// core queue.
    func fixReadingExtras() -> FixReadingExtras {
        dispatchPrecondition(condition: .onQueue(core))
        let originals = record.originals
        var extras = FixReadingExtras()
        extras.wifi = fixState.isWanted(.wifiOffWhileProtected) || !originals.wifiPower.isEmpty
        extras.smb = fixState.isWanted(.genericComputerName) || originals.smbNetBIOSName != nil || originals.smbServerDescription != nil
            || originals.computerName != nil || originals.localHostName != nil
        if fixState.isWanted(.browserWebRTCPolicy) || !originals.browserPolicies.isEmpty {
            extras.browserOwner = Helper.accountName(of: owner)
            extras.ownerHome = ownerHome
        }
        extras.routerAdvertised = fixState.isWanted(.ipv6OffOnPhysical)
        return extras
    }

    /// Takes back these targets of these fixes, three-way (`FixPlan.restore` over the record the
    /// originals give): each that still holds the helper's value gets its original; those back as
    /// they were and those somebody changed since (theirs) are forgotten once the steps are made
    /// (`StopTakeBack.forgettable`); one that cannot be read stays on record. `inline`: on the
    /// core queue (the stop), else off it. Returns the settings put back and those left. `limit`:
    /// the time of each step (the stop's deadline: a step out of time is not made, and its entry
    /// stays on record). `mayForget` false (a stop that could not take `fixes046WriteLock`, round
    /// 8): the steps are made, but nothing is forgotten, as a write of an apply may still land
    /// after the reading (`StopTakeBack.forgettable(_:locked:)`).
    @discardableResult
    func takeBack046(fixes: Set<FixID>, only: (FixTarget) -> Bool, owner: String?, inline: Bool, limit: ToolLimit = .fixed(30),
                     mayForget: Bool = true, read: () -> FixFacts) -> (done: Int, left: Int) {
        func onCore<T>(_ body: () -> T) -> T { inline ? body() : core.sync(execute: body) }
        var current = read()
        let fixRecord = onCore { () -> FixRecord in HelperFixes.fixRecord(originals: record.originals, current: current) }
        let plan = FixPlan.restore(record: fixRecord, current: current, fixes: fixes)
        var done = 0
        for step in plan.steps where only(step.target) {
            if FixReading.execute046(step, owner: owner, log: log, limit: limit) { done += 1 }
        }
        if done > 0 { current = read() }
        let after = FixPlan.restore(record: fixRecord, current: current, fixes: fixes)
        let forget = StopTakeBack.forgettable(after, locked: mayForget).filter(only)
        let theirs = after.conflicts.filter { only($0.target) }
        onCore { () -> Void in
            guard !forget.isEmpty else { return }
            HelperFixes.forget(forget, remaining: fixRecord, in: &record.originals)
            saveRecord()
        }
        // Round 7: by label, never by value (`HelperFixes.conflictsLine`).
        if let line = HelperFixes.conflictsLine(theirs) { log.write("take-back: changed by somebody since, left as the user set it: " + line) }
        let left = after.steps.filter { only($0.target) }.count + after.unreadable.filter(only).count
        return (done, left)
    }

    // MARK: Wi-Fi off while protected

    var wifiPowerConcerned: Bool {
        fixState.isWanted(.wifiOffWhileProtected) || !record.originals.wifiPower.isEmpty || record.originals.unknownItems["wifiPower"] != nil
    }

    /// A look, on the fixes queue: at every reading of the environment, when protection is
    /// switched and when an administrator chooses the fixes. One asked for meanwhile follows it.
    func considerWiFiPower(_ why: String) {
        dispatchPrecondition(condition: .onQueue(core))
        guard mode == .daemon else { return }
        guard wifiPowerConcerned else {
            if fixState.status[.wifiOffWhileProtected] != nil {
                fixState.status[.wifiOffWhileProtected] = nil
                saveFixes()
            }
            wifiPowerWait = nil
            wiredNetwork = nil
            wifiPowerFailures = 0
            lastWiFiPowerLine = nil
            return
        }
        guard !wifiPowerRunning else {
            wifiPowerAgain = true
            return
        }
        wifiPowerRunning = true
        fixesQueue.async { [self] in
            let done = wifiPowerPass()
            core.async {
                self.wifiPowerRunning = false
                self.finishWiFiPower(done)
                if self.wifiPowerAgain {
                    self.wifiPowerAgain = false
                    self.considerWiFiPower("again")
                }
            }
        }
    }

    /// One pass, on the fixes queue.
    func wifiPowerPass() -> (decision: WiFiPowerDecision, wired: Bool?, line: String?) {
        let facts = FixReading.wifiFacts()
        let decision: WiFiPowerDecision = core.sync {
            WiFiPower.decide(WiFiPowerInput(wanted: fixState.isWanted(.wifiOffWhileProtected), protectionEnabled: record.enabled, facts: facts,
                                            onRecord: !record.originals.wifiPower.isEmpty,
                                            laterVersion: record.originals.unknownItems["wifiPower"] != nil, probation: updateProbation))
        }
        switch decision {
        case .apply(let interfaces):
            let steps = WiFiPower.steps(facts).filter { step in
                if case .wifiPower(let interface) = step.target { return interfaces.contains(interface) }
                return false
            }
            // Record before write: each interface's power on disk before it goes off.
            let doable: [FixStep] = core.sync {
                let recorded = HelperFixes.keepOriginals(of: steps, facts: facts, in: &record.originals, at: now)
                guard !recorded || saveRecord() else { return [] }
                return HelperFixes.originalsKept(for: steps, in: record.originals)
            }
            var made = 0
            // Under the write lock, once the stop has not closed the gate (round 8).
            for step in doable where writeJudgedAtStop(step, owner: nil) { made += 1 }
            let after = FixReading.wifiFacts()
            let ok = !doable.isEmpty && WiFiPower.steps(after).isEmpty
            core.sync {
                wifiPowerFailures = ok ? 0 : wifiPowerFailures + 1
            }
            return (ok ? .inEffect : decision, after.wiredUplink, "wifi-power: turned off \(made) of \(steps.count) interface(s)")
        case .restore(let reason):
            let back = takeBack046(fixes: [.wifiOffWhileProtected], only: Helper.isWiFiTarget, owner: nil, inline: false) { FixReading.wifiFacts() }
            core.sync { wifiPowerFailures = 0 }
            return (decision, facts.wiredUplink, "wifi-power: restored (\(reason.rawValue)): \(back.done) back" + (back.left > 0 ? ", \(back.left) kept" : ""))
        case .inEffect, .wait:
            return (decision, facts.wiredUplink, nil)
        }
    }

    /// An apply's write that the stop's take-back judges (Wi‑Fi power off, a browser policy), off
    /// the core queue, once its original is on record and saved (round 8, L1-3): under
    /// `fixes046WriteLock`, and only while the stop has not closed `fixes046WriteGate`, with a
    /// limit of `StopTakeBack.lockedWrite`. The stop closes the gate and waits for the lock
    /// (`StopTakeBack.stopLockWait`, longer than such a write with its kill) before it reads: no
    /// write started before can land after its reading. The lock is never held across a
    /// `core.sync`. A write not made (the helper stops) leaves its original on record, which the
    /// stop finds as it was and forgets. Restores are not gated: they only put originals back.
    func writeJudgedAtStop(_ step: FixStep, owner: String?) -> Bool {
        guard !fixes046WriteGate.isClosed else { return false }
        guard fixes046WriteLock.lock(before: Date().addingTimeInterval(30)) else {
            log.write("fixes: the write lock was not free: a write was not made")
            return false
        }
        defer { fixes046WriteLock.unlock() }
        guard !fixes046WriteGate.isClosed else { return false }
        return FixReading.execute046(step, owner: owner, log: log, limit: .fixed(StopTakeBack.lockedWrite))
    }

    static func isWiFiTarget(_ target: FixTarget) -> Bool {
        if case .wifiPower = target { return true }
        return false
    }

    static func isSMBTarget(_ target: FixTarget) -> Bool {
        target == .smbNetBIOSName || target == .smbServerDescription
    }

    static func isBrowserPolicyTarget(_ target: FixTarget) -> Bool {
        if case .browserPolicy = target { return true }
        return false
    }

    func finishWiFiPower(_ done: (decision: WiFiPowerDecision, wired: Bool?, line: String?)) {
        dispatchPrecondition(condition: .onQueue(core))
        let status = WiFiPower.status(done.decision, wanted: fixState.isWanted(.wifiOffWhileProtected), failures: wifiPowerFailures)
        if fixState.status[.wifiOffWhileProtected] != status {
            fixState.status[.wifiOffWhileProtected] = status
            saveFixes()
        }
        wifiPowerWait = WiFiPower.waitReason(done.decision)
        wiredNetwork = done.wired
        let line = done.line ?? "wifi-power: \(done.decision)"
        if line != lastWiFiPowerLine {
            log.write(line)
            lastWiFiPowerLine = line
        }
    }

    // MARK: netbiosd following the names

    /// After a name was written (or written back), up to `HelperFixes.netbiosdFollow` seconds for
    /// netbiosd to set the SMB names from it: until they read as derived from `generic` (`settled`
    /// true for the fix), or no longer so (false, for its restore). Returns the last reading.
    static func waitForNetbiosd(generic: String, derived: Bool) -> FixFacts.SMBNames? {
        let deadline = Date().addingTimeInterval(HelperFixes.netbiosdFollow)
        var last = FixReading.smbNames()
        while Date() < deadline {
            if let names = last {
                let values = [names.netBIOSName, names.serverDescription].compactMap { $0 }
                let ours = !values.isEmpty && values.allSatisfy { FixPlan.isSMBOurs($0, generic: generic) }
                if ours == derived { return names }
            }
            usleep(1_000_000)
            last = FixReading.smbNames()
        }
        return last
    }

    /// After the names were written back (round 7): the SMB keys read once a second until
    /// netbiosd is done following them (`HelperFixes.netbiosdSettled`: every key has left the
    /// generic name's forms and readings `netbiosdSteady` apart agree), at most
    /// `HelperFixes.netbiosdRestoreWait`. Round 6 stopped at the first reading that was not all
    /// generic, and netbiosd's later follow wrote over the restore (z3 on macOS 27, f4256be5).
    /// Reads only; the decision is ZCCore's. The clock is never set back (`MonotonicClock`).
    /// Returns the last reading as well: what netbiosd changed since the names went back
    /// (`HelperFixes.netbiosdWrote`) is judged against it.
    static func waitForNetbiosdToSettle(generic: String) -> (wait: HelperFixes.NetbiosdWait, last: FixFacts.SMBNames?) {
        let start = MonotonicClock.seconds()
        var readings: [HelperFixes.NetbiosdReading] = []
        while true {
            let names = FixReading.smbNames()
            readings.append(HelperFixes.NetbiosdReading(at: MonotonicClock.seconds(), names: names))
            let state = HelperFixes.netbiosdSettled(readings: readings, generic: generic, start: start)
            switch state {
            case .wait: usleep(1_000_000)
            case .settled, .outOfTime: return (state, names)
            }
        }
    }

    // MARK: The Chrome country reset

    /// `AdminRequest.resetBrowserCountry`: refused while Chrome runs as the owner (or that cannot
    /// be told), then read, the values found recorded and saved, then removed, each step by the
    /// app's subcommand as the owner. Refused while a later version's item is on record.
    func resetBrowserCountry(_ browser: CountryResetBrowser, completion: @escaping (Bool) -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        switch browser {
        case .chrome: break
        }
        guard record.originals.unknownItems["browserCountry"] == nil, let name = Helper.accountName(of: owner) else {
            log.write("chrome-country: no owner, or a later version's reset is on record: refused")
            completion(false)
            return
        }
        let uid = owner
        fixesQueue.async { [self] in
            let ok = resetChromeCountry(owner: name, uid: uid)
            core.async { completion(ok) }
        }
    }

    private func resetChromeCountry(owner name: String, uid: uid_t) -> Bool {
        guard ChromeCountryReset.decide(chromeRunning: BrowserPrefsCall.chromeRunning(owner: uid)) == .readRecordRemove else {
            log.write("chrome-country: Chrome runs, or that could not be told: refused")
            return false
        }
        guard let read = BrowserPrefsCall.run(.readChromeCountry, owner: name) else {
            log.write("chrome-country: the subcommand gave no answer")
            return false
        }
        switch read.outcome {
        case .done: break
        case .noFile: return true
        case .unreadable, .chromeRunning, .notWritten:
            log.write("chrome-country: read: \(read.outcome.rawValue)")
            return false
        }
        // Record before write.
        let saved: Bool = core.sync {
            let entry = ChromeCountryReset.entryBeforeRemove(existing: record.originals.browserCountry, found: read.values, at: now)
            guard entry != record.originals.browserCountry else { return true }
            record.originals.browserCountry = entry
            return saveRecord()
        }
        guard saved else {
            log.write("chrome-country: the record could not be saved: nothing removed")
            return false
        }
        guard !read.values.isEmpty else { return true }
        let removed = BrowserPrefsCall.run(.removeChromeCountry, owner: name)
        log.write("chrome-country: remove: \(removed?.outcome.rawValue ?? "no answer") (\(removed?.values.count ?? 0) key(s))")
        return removed?.outcome == .done
    }

    /// Puts the recorded keys back, each only while it is absent (`ChromeCountryReset.restore`),
    /// and forgets the entry once nothing is left to put back. Returns whether nothing of it is
    /// left on record. `inline`: on the core queue, else off it. Restore-all and uninstall only:
    /// no stop takes the reset back (round 8, `StopTakeBack`).
    ///
    /// Local State is read whether Chrome runs or not (round 8; the subcommand reads it while
    /// Chrome runs): with every recorded key there again (Chrome wrote them) nothing is written
    /// and the entry goes; only a key to put back waits for Chrome to be closed.
    func restoreChromeCountry(inline: Bool, limit: ToolLimit = .fixed(20)) -> Bool {
        func onCore<T>(_ body: () -> T) -> T { inline ? body() : core.sync(execute: body) }
        guard let entry = onCore({ () -> BrowserCountryEntry? in record.originals.browserCountry }) else { return true }
        let uid = onCore { () -> uid_t in owner }
        guard let name = Helper.accountName(of: uid) else { return false }
        let running = BrowserPrefsCall.chromeRunning(owner: uid)
        var current: [String: ChromeCountryValue]?
        if let read = BrowserPrefsCall.run(.readChromeCountry, owner: name, limit: limit) {
            switch read.outcome {
            case .done: current = read.values
            case .noFile:
                // No Local State any more: nothing to put the values back into.
                onCore { () -> Void in
                    record.originals.browserCountry = nil
                    saveRecord()
                }
                return true
            case .unreadable, .chromeRunning, .notWritten: current = nil
            }
        }
        var forget = false
        switch ChromeCountryReset.restore(entry: entry, current: current, chromeRunning: running) {
        case .putBack(let values):
            let answer = BrowserPrefsCall.run(.restoreChromeCountry, values: values, owner: name, limit: limit)
            forget = answer?.outcome == .done
            log.write("chrome-country: put back: \(answer?.outcome.rawValue ?? "no answer") (\(answer?.restored.count ?? 0) key(s))")
        case .nothingLeft:
            forget = true
        case .unreadable, .chromeRunning:
            log.write("chrome-country: Chrome runs or Local State cannot be read: the values stay on record")
        }
        guard forget else { return false }
        onCore { () -> Void in
            record.originals.browserCountry = nil
            saveRecord()
        }
        return true
    }

    // MARK: The stop

    /// `kern.willshutdown` as `StopTakeBack.willShutdown` reads it; `nil` when it cannot be read.
    /// [需核实: that the flag is an integer readable by sysctlbyname, and set while launchd sends
    /// SIGTERM at a shutdown or a restart, on 15, 26 and 27]
    static func willShutdown() -> Bool? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.willshutdown", &value, &size, nil, 0) == 0, size == MemoryLayout<Int32>.size else { return nil }
        return StopTakeBack.willShutdown(sysctl: String(value))
    }

    /// At every stop, on the core queue (`stop`): the tunnel guard flushed; then, unless the Mac
    /// shuts down or an update to 0.4.6 or later is under way (`StopTakeBack.items`), Wi-Fi power
    /// and the browser policies go back, three-way: an older helper that starts next would never
    /// undo them. The fixes stay wanted: the next 0.4.6 start applies them again. Wi-Fi never comes
    /// back on at a shutdown. This is every stop but those two, not only a downgrade: a bootout,
    /// `launchctl kickstart -k` and the installer's own restart take the items back too, and the
    /// next start applies them again within seconds (z3 on macOS 27).
    ///
    /// Round 8: the SMB names and the Chrome country reset are never taken back at a stop (the
    /// reasons in `StopTakeBack`'s header): their entries stay on record for a later 0.4.6 off,
    /// restore-all or uninstall. The 0.4.5 installer places the new app before it boots this
    /// helper out, so nothing here may run the installed app.
    ///
    /// Round 8 (L1-3): before the take-back reads, the stop has closed `fixes046WriteGate` (`stop`)
    /// and takes `fixes046WriteLock` here, waiting at most `StopTakeBack.lockWait` (within the
    /// budget): no Wi-Fi or browser-policy write of an apply that started earlier can land after
    /// the reading. Without the lock the items are still taken back, but nothing is forgotten
    /// (`StopTakeBack.forgettable(_:locked:)`): a write may land after the reading, and the
    /// record must outlive it.
    ///
    /// Time: launchd waits for the end only so long. `since` is the stop's start (monotonic
    /// nanoseconds, `stop`). Every tool after the flush, readers included, runs against one
    /// deadline, what is left of `StopTakeBack.budget` (`StopTakeBack.limit`; 0.4.6, after the
    /// second review of the macOS layer: a fixed time per tool let an item of nine tools overrun
    /// launchd's limit): a tool out of time is not run, a reading not made leaves its entry on
    /// record, and an item whose time is spent before it starts is skipped, as is every one after
    /// it. Their entries stay on record (the next start, or `restore-all`, has them), and the log
    /// names the skipped items by label.
    func takeBackOnStop046(since: UInt64) {
        dispatchPrecondition(condition: .onQueue(core))
        guard mode == .daemon else { return }
        let start = Double(since) / 1_000_000_000
        let stopLimit = StopTakeBack.limit(start: start, clock: MonotonicClock.seconds)
        flushTunnelGuardOnStop(limit: stopLimit)
        let marker = Helper.readUpdateMarker()
        let fresh = HelperUpdate.isFresh(marker, now: now) ? marker : nil
        let items = StopTakeBack.items(marker: fresh, willShutdown: Helper.willShutdown())
        guard items.count > 1 else { return }
        let wifi = items.contains(.wifiPower) && !record.originals.wifiPower.isEmpty
        let policies = items.contains(.browserPolicies) && !record.originals.browserPolicies.isEmpty
        guard wifi || policies else { return }
        // No apply's write starts from here on (`stop` closed the gate already; closed again, as
        // closing is idempotent); one under way is waited for, within the budget.
        fixes046WriteGate.close()
        var locked = false
        if let wait = StopTakeBack.lockWait(start: start, now: MonotonicClock.seconds()) {
            locked = fixes046WriteLock.lock(before: Date().addingTimeInterval(wait))
        }
        defer { if locked { fixes046WriteLock.unlock() } }
        if !locked { log.write("stop: a write of the fixes did not end in time: what is taken back stays on record") }
        var back: [String] = []
        var skipped: [String] = []
        // Whether the next item may start (its label noted once the budget is spent).
        func starts(_ label: String) -> Bool {
            if !skipped.isEmpty || stopLimit.next() == nil {
                skipped.append(label)
                return false
            }
            return true
        }
        if wifi, starts("wifi") {
            let result = takeBack046(fixes: [.wifiOffWhileProtected], only: Helper.isWiFiTarget, owner: nil, inline: true, limit: stopLimit,
                                     mayForget: locked) {
                FixReading.wifiFacts(limit: stopLimit)
            }
            back.append("wifi \(result.done)/\(result.done + result.left)")
        }
        if policies, let name = Helper.accountName(of: owner), starts("browser policies") {
            let home = ownerHome
            let result = takeBack046(fixes: [.browserWebRTCPolicy], only: Helper.isBrowserPolicyTarget, owner: name, inline: true,
                                     limit: stopLimit, mayForget: locked) {
                var facts = FixFacts(uplinkHasIPv4: false)
                facts.browserPolicies = FixReading.browserPolicies(owner: name, home: home, limit: stopLimit)
                return facts
            }
            back.append("browser policies \(result.done)/\(result.done + result.left)")
        }
        if !back.isEmpty { log.write("stop: 0.4.6's changes taken back: " + back.joined(separator: ", ")) }
        if !skipped.isEmpty { log.write("stop: out of time, kept on record: " + skipped.joined(separator: ", ")) }
    }

    /// For the restore of everything, on the fixes queue, after no fix is wanted any more: the
    /// tunnel guard, Wi-Fi (its own look's restore, as protection may still be on) and Chrome's
    /// country. The SMB names and the browsers' policies go back with the other fixes
    /// (`restoreFixes`). Returns the kinds not back.
    func restore046() -> [String] {
        var left: [String] = []
        if restoreTunnelGuardForRestoreAll() { left.append("the tunnel guard") }
        let wifiLeft = core.sync { !record.originals.wifiPower.isEmpty }
        if wifiLeft {
            takeBack046(fixes: [.wifiOffWhileProtected], only: Helper.isWiFiTarget, owner: nil, inline: false) { FixReading.wifiFacts() }
            if core.sync(execute: { !record.originals.wifiPower.isEmpty }) { left.append("Wi-Fi power") }
        }
        if !restoreChromeCountry(inline: false) { left.append("Chrome's country") }
        return left
    }

    // MARK: The undo list

    /// After every save of the record: the undo list (`HelperExec046.undoText`) next to it, root
    /// 0600, written in one rename without following a link (`RootFiles.write`); removed when it
    /// has no line. The SMB lines need the generic name: until a reading of the fixes gave it
    /// (`runFixes`, `restoreFixes`, which write the list again as soon as they have it), the list
    /// holds every other line and no SMB line (`UndoList.lines` with no generic name). A failure
    /// is logged and does not fail the save. Wherever the record is touched (the core queue).
    func writeUndoList() {
        let originals = record.originals
        let text = HelperExec046.undoText(originals: originals, generic: undoGeneric, owner: owner == 0 ? nil : Int(owner))
        if let last = lastUndoText, last == text { return }
        let path = HelperNames.dataDirectory + "/undo-0.4.6.txt"
        let ok: Bool
        if let text = text {
            ok = RootFiles.write(Data(text.utf8), to: path)
        } else {
            ok = unlink(path) == 0 || errno == ENOENT
        }
        if ok {
            lastUndoText = .some(text)
        } else {
            log.write("the undo list could not be written")
        }
    }
}
