import Darwin
import Foundation
import ZCCore

/// What the helper does with each request (spec v2 §2.2, §3). Every request is decoded strictly in
/// ZCCore (`HelperChannel.decodeRequest`: size, shape, every field), on the core queue. The replies
/// never carry an original, the owner or anything of the fingerprint, and a refusal never says why.
///
/// - `heartbeat`: the agent's report is taken in (the node guard sees it first) and the status is
///   the answer, so that the agent sees the helper's own word on the exit at every heartbeat.
///   Processes the agent saw start are hints: they only make a freeze pass run at once. Location
///   Services that go off as the agent reads them start the zone guard afresh.
/// - `setProtected`: the list as the window sends it, whole; an app on record that cannot be
///   resolved now keeps what was resolved before (`ProtectedAppResolution.resolveAll`).
/// - `submitExit`: `HelperPolicy.consider`, then a decision (an accepted zone is written inside a
///   transition). Refused unseen while the session is ending.
/// - `sessionEnding` / `sessionResumed`: see `HelperSessionState`.
/// - `selfTest`: read-only, at most once a minute; the answer is the status.
/// - `admin`: authd first (`Authorizer`), then the request, then the zone guard starts afresh for
///   the requests that do not clear it themselves.
extension Helper {
    func handle(_ data: Data, reply: @escaping (Data) -> Void) {
        core.async { [self] in
            let request: HelperRequest
            do {
                request = try HelperChannel.decodeRequest(data, catalog: catalog, userHome: ownerHome)
            } catch {
                let failure = (error as? HelperMessageError) ?? .malformed
                log.write("a request was not taken: \(failure.rawValue)")
                send(failure.reply, reply)
                return
            }
            switch request {
            case .status:
                // 0.4.6: whichever status first names the tunnel guard's apply (the service asks
                // for one after every administrative request), the agent measures for it and sends
                // a heartbeat at once; that heartbeat says it had it (`TunnelGuard.noteNamed`).
                sendStatusToAgent(reply)
            case .heartbeat(let agentReport):
                take(agentReport)
                // 0.4.6: the answer names the tunnel guard's apply that waits (for an agent that
                // reads it); the agent's next heartbeat says it had it (`TunnelGuard.noteNamed`).
                sendStatusToAgent(reply)
            case .submitExit(let submission):
                // Not while the session is ending: the lock is suspended and the agent had no word
                // on the path when it measured. The agent sends it again once the helper says
                // unconfirmed after the session went on (review: agent-gate-open-during-session-ending).
                guard !session.isEnding(at: clock.now()) else {
                    log.write("an exit was submitted while the session is ending: not considered")
                    send(.refused, reply)
                    return
                }
                // An exit the agent says a VPN's own daemon measured counts only on what root sees
                // itself: that daemon running, and the route in a tunnel (0.4.0).
                let vouches = DaemonVPNPolicy.vouchesForExit(daemonVPN, environment: recentEnvironment(mono: clock.now()))
                let verdict = HelperPolicy.consider(submission, record: &record, now: now, catalog: catalog, daemonVouches: vouches)
                lastSubmission = submission
                lastVerdict = verdict
                saveRecord()
                log.write("an exit was submitted: \(verdict)")
                // 0.4.6: a measurement the agent made with the tunnel guard's apply in hand.
                noteSubmittedExit(verdict)
                reconcile("submission")
                send(verdict.reply, reply)
            case .sessionEnding:
                session.ending(at: clock.now())
                reconcile("the session is ending")
                send(.accepted, reply)
            case .sessionResumed:
                session.resumed()
                reconcile("the session goes on")
                send(.accepted, reply)
            case .selfTest:
                runSelfTest { self.sendStatusToAgent(reply) }
            case .admin(let adminRequest, let authorization):
                admin(keepingUnseenFixes(adminRequest), authorization: authorization, reply: reply)
            case .installUpdate(let submission):
                installUpdate(submission, reply: reply)
            case .listSavedWiFi:
                listSavedWiFi(reply: reply)
            }
        }
    }

    /// A status to the agent, as the answer to one of its requests (`.status`, `.heartbeat`,
    /// `.selfTest`): every one that names the tunnel guard's apply is noted as named
    /// (`TunnelGuard.noteNamed`, 0.4.6, after the second review of the macOS layer). The agent
    /// reacts to the first status that names an apply, whatever it answered, with a measurement
    /// and a heartbeat right behind it; a heartbeat that reaches the helper after any such answer
    /// went out says the agent had it. [需核实: as for heartbeats, that XPC delivers one
    /// connection's messages in order; and a heartbeat the agent sent before a `.status` answer
    /// reached it, but that arrives after it went out, is taken as sent with the apply in hand:
    /// a submission it sent before it saw the apply could then count, within the window only]
    private func sendStatusToAgent(_ reply: @escaping (Data) -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        let answer = status()
        TunnelGuard.noteNamed(&tunnelGuardMemory, sent: answer.tunnelGuardApplied)
        send(.status(answer), reply)
    }

    /// The agent chose the fixes from the status it last got, which names only what the version of
    /// its last heartbeat decodes (none of 0.4.5's before the first heartbeat after the helper
    /// started): a wanted fix it could not see stays wanted (`FixVersions.keepingUnseen`, review
    /// WIRE-1). Before the admission, so that a request that leaves out only those is the same
    /// choice again. Only the agent's requests come here; `zonecloakd admin set-fixes` does not.
    private func keepingUnseenFixes(_ request: AdminRequest) -> AdminRequest {
        dispatchPrecondition(condition: .onQueue(core))
        guard case .applyFixes(let asked) = request else { return request }
        let kept = FixVersions.keepingUnseen(asked, wanted: fixState.wanted, agentVersion: report?.version)
        guard kept.count != asked.count else { return request }
        log.write("fixes the agent's status could not show stay wanted: \(kept.count - asked.count)")
        return .applyFixes(kept)
    }

    /// An administrative request (0.4.0, `HelperPolicy.admit`): the helper decides first whether it
    /// needs an administrator at all. One that can only add protection is carried out without authd
    /// (`HelperPolicy.commit`); one that needs an administrator and came without an authorisation
    /// is answered "needs an administrator" with nothing done; the rest goes to authd as before.
    /// One request at a time (`authorizing`), from here until its change is in the record and its
    /// reply is on the way: two password-free changes built from the same list must not lose one.
    private func admin(_ request: AdminRequest, authorization: AdminAuthorization, reply: @escaping (Data) -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        guard !authorizing else {
            send(.refused, reply)
            return
        }
        let admission = HelperPolicy.admit(request, authorization: authorization, record: record, wantedFixes: fixState.wanted)
        switch admission {
        case .needsAuthorization:
            log.write("an administrative request that needs an administrator came without an authorisation: \(request)")
            send(admission.reply ?? .needsAdmin, reply)
        case .free(let ticket):
            authorizing = true
            log.write("an administrative request that needs no administrator: \(request)")
            performFree(ticket, again: false) { answer in
                self.authorizing = false
                self.send(answer, reply)
            }
        case .askAuthd:
            authorizing = true
            log.write("an administrative request: \(request)")
            Authorizer.queue.async {
                let granted = Authorizer.check(authorization, for: request)
                self.core.async {
                    guard granted else {
                        self.authorizing = false
                        self.log.write("the administrator's authorisation was not given")
                        self.send(.needsAdmin, reply)
                        return
                    }
                    // Forgetting networks answers its counts (0.4.5).
                    if case .forgetWiFiNetworks(let names) = request {
                        self.forgetWiFiNetworks(names) { removed, failed in
                            self.authorizing = false
                            self.send(.forgotten(removed: removed, failed: failed), reply)
                        }
                        return
                    }
                    self.perform(request) { ok in
                        self.authorizing = false
                        self.send(ok ? .accepted : .refused, reply)
                    }
                }
            }
        }
    }

    /// Carries out a password-free request: the new apps resolved off the core queue (and only
    /// those: `ProtectedAppResolution.resolveAdded`), then `HelperPolicy.commit` against the record
    /// as it is then. A record that changed meanwhile is admitted once more, as it is now; what is
    /// then an administrator's is answered so. Never touched here: the zone guard's count, the
    /// manual zone, following, the originals.
    private func performFree(_ ticket: AdminTicket, again: Bool, completion: @escaping (HelperReply) -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        guard case .setProtected = ticket.request else {
            commitFree(ticket, resolvedAdded: [], again: again, completion: completion)
            return
        }
        let home = ownerHome
        let owner = self.owner
        fixesQueue.async { [self] in
            let resolved = ProtectedAppResolution.resolveAdded(ticket) { app in Helper.resolve(app, userHome: home, owner: owner) }
            core.async {
                switch resolved {
                case .success(let added):
                    self.commitFree(ticket, resolvedAdded: added, again: again, completion: completion)
                case .failure(let failure):
                    self.log.write("the protected list was refused: \(failure.rawValue)")
                    completion(.refused)
                }
            }
        }
    }

    private func commitFree(_ ticket: AdminTicket, resolvedAdded: [ProtectedApp], again: Bool, completion: @escaping (HelperReply) -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        switch HelperPolicy.commit(ticket, resolvedAdded: resolvedAdded, record: &record, wantedFixes: fixState.wanted) {
        case .committed(let changed):
            switch ticket.request {
            case .setProtected:
                if changed {
                    saveRecord()
                    log.write("the protected list now holds \(record.protectedApps.count) apps (added without an administrator)")
                    reconcile("the protected list grew")
                }
                completion(.accepted)
            case .setEnabled:
                if changed {
                    saveRecord()
                    log.write("protection was turned on")
                    reconcile("protection was switched")
                }
                completion(.accepted)
            case .applyFixes:
                runFixes(reason: "the fixes chosen were asked for again", scope: .admin) {
                    self.considerDNSFollow("the fixes chosen were asked for again")
                    self.considerDeviceRegion("the fixes chosen were asked for again")
                    self.considerTunnelGuard("the fixes chosen were asked for again")
                    self.considerWiFiPower("the fixes chosen were asked for again")
                    completion(.accepted)
                }
            case .manualZone, .restoreAll, .forgetWiFiNetworks, .pauseTunnelGuard, .resetBrowserCountry:
                completion(.refused)
            }
        case .stale:
            guard !again else {
                log.write("the record changed twice while a request was carried out: refused")
                completion(.refused)
                return
            }
            switch HelperPolicy.admit(ticket.request, authorization: .absent, record: record, wantedFixes: fixState.wanted) {
            case .free(let fresh):
                performFree(fresh, again: true, completion: completion)
            case .askAuthd, .needsAuthorization:
                log.write("the record changed meanwhile; the request now needs an administrator")
                completion(.needsAdmin)
            }
        case .refused:
            log.write("an administrative request was refused at its commit")
            completion(.refused)
        }
    }

    func send(_ message: HelperReply, _ reply: (Data) -> Void) {
        reply((try? HelperChannel.encode(message)) ?? Data(#"{"reply":"refused"}"#.utf8))
    }

    /// Takes in the agent's report (validated already). Location Services that read off now where
    /// they read on (or were not known) are the end of the usual fight over the zone: the zone guard
    /// starts afresh at once, instead of leaving the apps frozen for the rest of its ten minutes
    /// (`ZoneGuard.causeGone`; field review HELPER-SIP-3, LOCK-5).
    func take(_ agentReport: AgentReport) {
        let before = report?.locationServicesEnabled
        report = agentReport
        reportAt = clock.now()
        nodeGuard.observe(agentReport)
        // 0.4.6: a heartbeat after an answer that named the tunnel guard's apply: the agent has
        // it, and what it submits from now on was measured through the guard. The report's own
        // exit state never confirms the guard (`noteSubmittedExit`).
        TunnelGuard.noteHeartbeat(&tunnelGuardMemory)
        if !agentReport.launchedPids.isEmpty && lock.frozen { freeze() }
        checkLocationFix()
        retryLocationIfDue()
        // A new word from the agent on the DNS in effect (0.4.4): the system DNS fix's target is
        // verified, or found answering for real, at once.
        let word = HelperLoop.probedFakeIP(report: agentReport, dnsServers: readDNSServers)
        if word != lastDNSFollowWord {
            lastDNSFollowWord = word
            considerDNSFollow("the agent's word on the DNS")
        }
        if ZoneGuard.causeGone(before: before, after: agentReport.locationServicesEnabled), !record.zoneGuardRewrites.isEmpty {
            record.zoneGuardRewrites = []
            saveRecord()
            reconcile("Location Services went off: the zone guard starts afresh")
            return
        }
        reconcile(nil)
    }

    // MARK: Administrative requests

    /// Carries out a request an administrator authorised (or root asked for through `admin`).
    func perform(_ request: AdminRequest, completion: @escaping (Bool) -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        switch request {
        case .setProtected(let apps):
            resolveProtected(apps) { resolved in
                guard let resolved = resolved else {
                    completion(false)
                    return
                }
                self.record.protectedApps = resolved
                self.record.zoneGuardRewrites = []
                self.saveRecord()
                self.thawUnprotected()
                self.log.write("the protected list now holds \(resolved.count) apps")
                self.reconcile("the protected list changed")
                completion(true)
            }
        case .setEnabled(let on):
            record.enabled = on
            record.zoneGuardRewrites = []
            saveRecord()
            log.write(on ? "protection was turned on" : "protection was turned off")
            reconcile("protection was switched")
            // 0.4.6: the guard and Wi-Fi off stand only while protection is on.
            considerTunnelGuard("protection was switched")
            considerWiFiPower("protection was switched")
            completion(true)
        case .manualZone(let zone):
            let outcome = HelperPolicy.manual(zone, record: &record, now: now, catalog: catalog)
            // Following again: the verdict on the last submission may be the one that stopped it,
            // and the exit is composed from it. Without it the exit is unconfirmed, and the agent
            // submits the exit it confirmed again (`ProtectionAgent.resubmitWanted`), to be judged
            // afresh; otherwise the apps would stay frozen until the exit's address changed
            // (review: follow-again after stopped following).
            if case .following = outcome {
                lastSubmission = nil
                lastVerdict = nil
            }
            saveRecord()
            log.write("manual zone: \(outcome)")
            reconcile("manual zone")
            if case .refused = outcome { completion(false) } else { completion(true) }
        case .applyFixes(let fixes):
            fixState.setWanted(fixes)
            saveFixes()
            record.zoneGuardRewrites = []
            saveRecord()
            runFixes(reason: "an administrator asked for the fixes", scope: .admin) {
                // The system DNS fix (0.4.4) is decided by its own looks: one at once, so that
                // turning it on or off takes effect without waiting for the next reading.
                self.considerDNSFollow("an administrator asked for the fixes")
                // The region fix (0.4.5): a load is tried at once on an administrator's word.
                self.deviceRegionMemory.loadDue = true
                self.considerDeviceRegion("an administrator asked for the fixes")
                // The local-network fixes (0.4.5) likewise, by their own looks.
                self.considerLeasePin("an administrator asked for the fixes")
                self.considerRouterBlock("an administrator asked for the fixes")
                // 0.4.6: the tunnel guard and Wi-Fi off, by their own looks; turning the guard
                // off forgets what failed before (`TunnelGuard.noteNotWanted`).
                self.considerTunnelGuard("an administrator asked for the fixes")
                self.considerWiFiPower("an administrator asked for the fixes")
                completion(true)
            }
        case .restoreAll:
            restoreAll { ok, _ in completion(ok) }
        case .forgetWiFiNetworks(let names):
            forgetWiFiNetworks(names) { _, failed in completion(failed == 0) }
        case .pauseTunnelGuard(let minutes):
            pauseTunnelGuard(minutes: minutes, completion: completion)
        case .resetBrowserCountry(let browser):
            resetBrowserCountry(browser, completion: completion)
        }
    }

    /// Resolves the apps as `ProtectedAppResolution` says (real paths, the identifier, Apple's
    /// folders root's), off the core queue; `nil` when a new or changed one cannot be protected.
    /// An app the record holds as it is keeps what was resolved when it was protected if it cannot
    /// be resolved now (deleted since): the window sends the whole list with every change, and one
    /// app gone must not make every later change fail (field review W2).
    private func resolveProtected(_ apps: [ProtectedApp], completion: @escaping ([ProtectedApp]?) -> Void) {
        let home = ownerHome
        let owner = self.owner
        let recorded = record.protectedApps
        fixesQueue.async { [self] in
            // Counted as they are tried; a list that is put in place kept every one of them as it was.
            var unresolved = 0
            let result = ProtectedAppResolution.resolveAll(apps, recorded: recorded) { app in
                let resolution = Helper.resolve(app, userHome: home, owner: owner)
                if case .failure = resolution { unresolved += 1 }
                return resolution
            }
            let kept = unresolved
            core.async {
                switch result {
                case .success(let resolved):
                    if kept > 0 { self.log.write("protected apps that are gone from their place, kept as they were protected: \(kept)") }
                    completion(resolved)
                case .failure(let failure):
                    self.log.write("the protected list was refused: \(failure.rawValue)")
                    completion(nil)
                }
            }
        }
    }

    /// One app: the bundle's real path, its executable's real path, the identifier its Info.plist
    /// says, and whether both are root's. An app in the owner's ~/Applications is protected only
    /// when nobody but the owner and root can change it, from its bundle down to its executable,
    /// with no link on the way (`ProtectedAppResolution.checkUserCopy`, 0.4.0).
    static func resolve(_ app: ProtectedApp, userHome: String, owner: uid_t) -> Result<ProtectedApp, ProtectedAppResolution.Failure> {
        let bundle = RootFiles.realPath(app.bundlePath)
        let info: (identifier: String?, executable: String?) = bundle.map(RootFiles.bundleInfo) ?? (identifier: nil, executable: nil)
        let executable = bundle.flatMap { bundle in
            info.executable.flatMap { RootFiles.realPath(BundleInfo.executablePath(bundle: bundle, name: $0)) }
        }
        let rootOwned = [bundle, executable].allSatisfy { path in path.flatMap(RootFiles.ownership)?.uid == 0 }
        let resolution = ProtectedAppResolution.resolve(app, realBundle: bundle, realExecutable: executable, resolvedIdentifier: info.identifier,
                                                        rootOwned: rootOwned, userHome: userHome)
        return ProtectedAppResolution.checkUserCopy(resolution, userHome: userHome, ownerUID: owner, stat: RootFiles.ownership)
    }

    // MARK: Restore

    /// Puts the Mac back (the uninstaller's first step, or an administrator's request), with the
    /// protected apps frozen throughout: the fixes and the stored cities first, then the zone link
    /// (putting a fix back may make the system write the zone again, and the link is what must be
    /// left as it was: `ZoneWriting.restore` watches it for a few seconds); then the record forgets
    /// the accepted zone (`HelperPolicy.restoreAll`), protection is left off so that nothing freezes
    /// again before the helper is removed, and the apps go on.
    ///
    /// Completes with whether everything is back, and a line for the administrator saying what is
    /// not (by kind, never by value). The uninstaller removes the helper and its record only on
    /// success: what is not back keeps its original on record (review HR-1). After a restore the
    /// Mac's own zone link is recorded again as the original, so that a helper switched on again
    /// without a restart accepts exits (review HS-5).
    func restoreAll(completion: @escaping (Bool, String) -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        holdFrozen = true
        transition = true
        // No fix is wanted from now on: a check that starts while the restore runs (the stored
        // cities every minute and after a zone write, IPv6 after a reading of the network) would
        // otherwise apply again, after the restore, what the restore put back. A run already under
        // way is ahead of the restore on the fixes queue, which takes back what it did.
        fixState.setWanted([])
        saveFixes()
        freeze()
        let listed = listedZones
        // The kept lease and the router block (0.4.5) first, on the fixes queue: the lease hands
        // the system DNS fix's original back before that fix's settings go back.
        fixesQueue.async { [self] in
            // 0.4.6: the tunnel guard, Wi-Fi and Chrome's country too (`restore046`).
            let lanLeft = restoreLocalNetwork() + restore046()
            core.async { self.restoreAllFixes(listed: listed, lanLeft: lanLeft, completion: completion) }
        }
    }

    private func restoreAllFixes(listed: [String]?, lanLeft: [String], completion: @escaping (Bool, String) -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        restoreFixes(nil) { left in
            self.restoreDeviceRegion { regionBack in
                let original = self.record.originals.zoneLink
                self.writerQueue.async { [self] in
                    // `admin` with no helper running has not read the list: read here, as root.
                    let names = listed ?? SystemsetupParse.listedZones(Runner.run("/usr/sbin/systemsetup", ["-listtimezones"], timeout: 30).output)
                    let restored = original.map { ZoneWriting.restore(original: $0.value, listed: names) }
                    core.async {
                        let linkBack = restored?.ok ?? true
                        if linkBack {
                            self.record.originals.forget(\.zoneLink)
                        } else {
                            self.log.write("the zone link could not be put back; its original stays on record")
                        }
                        self.linkText = RootFiles.linkText(ZoneWriting.localtime)
                        HelperPolicy.restoreAll(record: &self.record, now: self.now)
                        self.record.enabled = false
                        self.fixState.setWanted([])
                        self.saveFixes()
                        self.writtenZone = nil
                        self.transition = false
                        self.holdFrozen = false
                        if linkBack { self.recordOriginals() }
                        self.saveRecord()
                        let kinds = Helper.restoreKinds(left)
                        self.log.write("restored: zone link \(restored?.logText ?? "not on record"), "
                                       + (left.isEmpty ? "fixes back" : "fixes not back: \(kinds.joined(separator: ", "))")
                                       + (regionBack ? "" : "; the region not back") + "; protection off")
                        self.reconcile("restored")
                        var problems: [String] = []
                        if !linkBack { problems.append("the zone link") }
                        problems += kinds + lanLeft
                        // The region fix (0.4.5): its value and its kext, by kind.
                        if !regionBack { problems.append("the region") }
                        completion(problems.isEmpty, problems.isEmpty ? "restored" : "not put back: " + problems.joined(separator: ", "))
                    }
                }
            }
        }
    }

    /// What a setting that is not back is, in words for the administrator: its kind, never its
    /// value (a network service's name is no value of the person's, but a city or a name would be).
    static func restoreKinds(_ targets: [FixTarget]) -> [String] {
        var kinds: [String] = []
        for target in targets {
            let kind: String
            switch target {
            case .locationServices: kind = "Location Services"
            case .ipv6(let service): kind = "IPv6 of the network service \(service)"
            case .computerName, .localHostName, .hostName: kind = "the computer's names"
            case .ipconfigVerbose: kind = "ipconfig's verbose mode"
            case .ipconfigHideWiFiInfo: kind = "ipconfig's Wi-Fi redaction"
            case .timeServer: kind = "the network time server"
            case .cityKey: kind = "the stored city"
            case .automaticZone: kind = "automatic time zone"
            case .regionFormat: kind = "the region format"
            case .preferredLanguages: kind = "the preferred languages"
            // One word for every service (0.4.4): unlike IPv6's, not by the service's name.
            case .dnsServers: kind = "systemDNS"
            // 0.4.6: by kind, never an interface's name or a domain.
            case .wifiPower: kind = "Wi-Fi power"
            case .smbNetBIOSName, .smbServerDescription: kind = "the SMB names"
            case .browserPolicy: kind = "the browsers' WebRTC policies"
            }
            if !kinds.contains(kind) { kinds.append(kind) }
        }
        return kinds
    }

    // MARK: Self-test

    /// The read-only self-test, at most once a minute (at the start, and when the agent asks).
    func runSelfTest(_ completion: @escaping () -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        if let last = selfTestAt, clock.now() - last < 60 {
            completion()
            return
        }
        selfTestAt = clock.now()
        let pin = self.pin
        // A queue of its own: a self-test must not hold up a reading of the network.
        selfTestQueue.async { [self] in
            let result = SelfTest.run(pin: pin)
            core.async {
                self.selfTest = result
                self.preboot = result.preboot
                self.log.write("\(result)")
                completion()
            }
        }
    }
}
