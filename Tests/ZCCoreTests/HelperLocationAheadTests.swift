import XCTest
@testable import ZCCore

/// Location Services where locationd's file is ahead of locationd (second review round of 0.3.1):
/// the file holds a value of the helper's that locationd never read, so the value a write replaces
/// is not what locationd holds, and "undoing" a write whose restart stopped nothing would put the
/// file wrong again. That is the state 0.3.0 left on a field Mac (off in the file, on in locationd,
/// the original on record), and its mirror after a restore whose restart is owed.
///
/// The Mac here has the two values apart, the file and what locationd holds, and the passes are
/// replayed as Fixes.swift composes them: runFixes, takeBack, restoreFixes, restoreAll.
final class HelperLocationAheadTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let nothingStopped: [LocationdRestart.Outcome] = [.unknown, .notLocationd, .refused]
    private let only: [FixID] = [.locationServicesOff]

    /// A Mac with a helper on it. Only Location Services are looked at: nothing else is wanted or
    /// on record.
    private struct Mac {
        /// locationd's preferences, as the helper reads and writes them.
        var file: Bool
        /// What locationd holds: read from the file only when it starts.
        var locationd: Bool
        /// How a restart of locationd goes on this Mac.
        var restart: LocationdRestart.Outcome
        var originals = HelperOriginals()
        var state = HelperFixState()
        /// The agent's last reading, as the helper has it (`nil`: no agent reported).
        var agent: Bool?
        /// What was written to the file and how many times locationd was asked to restart.
        var writes: [Bool] = []
        var restarts = 0

        var facts: FixFacts {
            FixFacts(locationServices: file, cityKeys: [:], networkServices: [], uplinkHasIPv4: true, names: nil, modelFamily: nil,
                     ipconfigVerbose: false)
        }

        /// FixReading.restartLocationd: locationd reads the file when it was stopped (seen back or
        /// not), and runs on with what it held where nothing was stopped.
        mutating func restartLocationd() -> LocationdRestart.Outcome {
            restarts += 1
            if !restart.nothingStopped { locationd = file }
            return restart
        }

        /// FixReading.setLocationServices.
        mutating func setLocationServices(_ on: Bool, fileAhead: Bool) -> LocationWrite.Result {
            file = on
            writes.append(on)
            let outcome = restartLocationd()
            return LocationWrite.finish(restart: outcome, fileAhead: fileAhead) {
                file = !on
                writes.append(!on)
                return true
            }
        }

        /// Helper.carryOut, for the one kind of step there is here.
        mutating func carryOut(_ step: FixStep, restoring: Bool, location: inout LocationAttempt) -> Bool {
            guard case .locationServices(let on)? = HelperFixes.command(for: step) else { return false }
            let ahead = LocationWrite.fileAhead(restoring: restoring, writing: on, restartOwed: state.locationRestartOwed,
                                                neverTook: state.locationNeverTook, agentReading: agent)
            let result = setLocationServices(on, fileAhead: ahead)
            location = .wrote(result)
            return result.made
        }

        /// Helper.runFixes. Returns the log's lines.
        @discardableResult
        mutating func runFixes(_ scope: HelperFixScope, now: Timestamp) -> [String] {
            let wanted = Set(state.wanted).intersection(HelperFixes.helperFixes)
            let tryable = HelperFixes.tryable(scope: scope, wanted: state.wanted, status: state.status)
            let previous = state.status
            let agentLocation = agent
            let before = facts
            let steps = FixPlan.plan(current: before, wanted: tryable, exitCountry: nil)
            let blockers = FixPlan.blockers(current: before, wanted: tryable, exitCountry: nil)
            HelperFixes.keepOriginals(of: steps, facts: before, in: &originals, at: now)
            let doable = HelperFixes.originalsKept(for: steps, in: originals)
            let onRecord = originals.locationServices != nil
            var carried: [FixStep] = []
            var location = LocationAttempt.nothing
            for step in doable where carryOut(step, restoring: false, location: &location) { carried.append(step) }
            if HelperFixes.restartsLocationdAlone(scope: scope, tried: tryable, steps: steps, status: previous[.locationServicesOff],
                                                  originalOnRecord: onRecord, agentReading: agentLocation, file: file) {
                location = .restartedAlone(restartLocationd())
            }
            var after = carried.isEmpty ? before : facts
            let remaining = FixPlan.plan(current: after, wanted: tryable, exitCountry: nil)
            let back: Set<FixID> = HelperFixes.takesBackUnwanted(scope) ? Set(HelperFixes.helperFixes).subtracting(wanted) : []
            if !back.isEmpty { takeBack(back, current: &after) }
            let run = HelperFixRun(tried: tryable, planned: tryable, statusBefore: previous, steps: steps, remaining: remaining,
                                   blockers: blockers, carriedOut: carried, location: location, ipv6OnRecord: false)
            return state.take(run, now: now)
        }

        /// Helper.takeBack.
        mutating func takeBack(_ fixes: Set<FixID>, current: inout FixFacts) {
            let record = HelperFixes.fixRecord(originals: originals, current: current)
            let owed = state.locationRestartOwed
            let restore = FixPlan.restore(record: record, current: current, fixes: fixes)
            var done: [FixTarget] = []
            var location = LocationAttempt.nothing
            for step in restore.steps where carryOut(step, restoring: true, location: &location) { done.append(step.target) }
            if HelperFixes.restoreRestartsLocationd(owed: owed, record: record, current: current, fixes: fixes) {
                location = .restartedAlone(restartLocationd())
            }
            if !done.isEmpty { current = facts }
            state.tookBack(location)
            let back = HelperFixes.settled(record: record, current: current, fixes: fixes, locationRestartOwed: state.locationRestartOwed)
            HelperFixes.forget(back, remaining: record, in: &originals)
        }

        /// Helper.restoreAll, as far as the fixes go: nothing is wanted from now on, everything is
        /// taken back, and what is not back is named. An empty answer is what lets the uninstaller
        /// remove the helper without --force.
        mutating func restoreAll() -> [FixTarget] {
            state.setWanted([])
            var current = facts
            let chosen = Set(HelperFixes.helperFixes)
            takeBack(chosen, current: &current)
            let remaining = HelperFixes.fixRecord(originals: originals, current: current)
            let left = HelperFixes.notBack(record: remaining, current: current, fixes: chosen, locationRestartOwed: state.locationRestartOwed)
            state.setWanted([])
            return left
        }

        /// An administrator ticks or unticks fixes (`applyFixes`).
        mutating func apply(_ fixes: [FixID], now: Timestamp) {
            state.setWanted(fixes)
            runFixes(.admin, now: now)
        }

        /// The agent reports what CoreLocation says, which is what locationd holds (Helper.take and
        /// checkLocationFix).
        mutating func heartbeat(now: Timestamp) {
            agent = locationd
            guard state.isWanted(.locationServicesOff) else { return }
            let current = state.status[.locationServicesOff]
            guard let next = HelperFixes.locationCheck(current: current, writtenAt: state.locationWrittenAt, agentReading: agent, now: now),
                  next != current else { return }
            state.status[.locationServicesOff] = next
            if next != .pending { state.locationWrittenAt = nil }
        }

        /// The Mac restarts: locationd starts and reads its file. (The helper's own start is a
        /// `runFixes(.start)` of the caller's.)
        mutating func reboot() { locationd = file }
    }

    /// The state 0.3.0 left on a field Mac: the fix wrote "off" as _locationd, `kickstart -k` was
    /// refused, the fix stood as impossible, and the original was on record. Off in the file, on in
    /// locationd.
    private func left030(restart: LocationdRestart.Outcome, agent: Bool? = nil) throws -> Mac {
        var mac = Mac(file: false, locationd: true, restart: restart)
        mac.originals.keep(\.locationServices, true, at: t0 - 86_400)
        mac.state = try JSONDecoder().decode(HelperFixState.self, from: Data(
            #"{"wanted":["locationServicesOff"],"status":{"locationServicesOff":"cannotOnThisMac"},"cityKeysReturned":false}"#.utf8))
        mac.agent = agent
        return mac
    }

    // MARK: Taking the fix back from the state 0.3.0 left

    /// The finding as reported: the restore wrote "on", which is what locationd holds, could stop
    /// nothing, and "undid" the write to "off". Every pass said "not put back: Location Services",
    /// and after `uninstall.sh --force` the file stayed off under a locationd that held on, so
    /// Location Services went off at the next restart of the Mac, with ZoneCloak gone.
    func testAForcedUninstallFromTheStateThatWasLeftEndsWithTheFileAtTheOriginal() throws {
        for outcome in nothingStopped {
            for agent in [nil, true] as [Bool?] {
                var mac = try left030(restart: outcome, agent: agent)
                // 0.3.1 starts: the file reads off and the fix never took, so locationd alone is
                // restarted, and that stops nothing on this Mac.
                mac.runFixes(.start, now: t0)
                XCTAssertEqual(mac.state.status[.locationServicesOff], .cannotOnThisMac)
                XCTAssertEqual(mac.writes, [], "nothing to write: the file reads as wanted")
                XCTAssertEqual(mac.restarts, 1)

                // uninstall.sh: the helper's restore-all, twice (the second run of the script), then --force.
                for pass in 1...2 {
                    let left = mac.restoreAll()
                    XCTAssertEqual(left, [.locationServices], "\(outcome) pass \(pass): locationd was not seen to read it, so not back yet")
                    XCTAssertTrue(mac.file, "\(outcome) pass \(pass): the file holds the original, which is what locationd holds")
                    XCTAssertTrue(mac.locationd)
                    XCTAssertTrue(mac.state.locationRestartOwed)
                    XCTAssertEqual(mac.originals.locationServices?.value, true, "on record until a restart was seen to work")
                }
                XCTAssertEqual(mac.writes, [true], "written once, and never back to the helper's value")
                // --force removes the helper and its record as they are. The Mac restarts some day.
                mac.reboot()
                XCTAssertTrue(mac.locationd, "\(outcome): Location Services as they were before ZoneCloak, for good")
                XCTAssertTrue(mac.file)
            }
        }
    }

    /// The same start, on a Mac whose locationd can be restarted after all at a later pass: the
    /// write that was left standing is finished by a restart alone, and everything is back.
    func testAWriteLeftStandingIsFinishedByARestartAloneAndThenForgotten() throws {
        var mac = try left030(restart: .refused)
        XCTAssertEqual(mac.restoreAll(), [.locationServices])
        XCTAssertTrue(mac.state.locationRestartOwed)
        for outcome in [LocationdRestart.Outcome.restarted, .notRunning] {
            var later = mac
            later.restart = outcome
            XCTAssertEqual(later.restoreAll(), [], outcome.rawValue)
            XCTAssertEqual(later.writes, [true], "only the restart was left to do")
            XCTAssertEqual(later.restarts, 2)
            XCTAssertFalse(later.state.locationRestartOwed)
            XCTAssertNil(later.originals.locationServices)
            XCTAssertTrue(later.file)
            XCTAssertTrue(later.locationd)
        }
        // Stopped and not seen back in time: locationd reads the file when launchd starts it, but
        // nobody saw that, so the next pass asks once more.
        mac.restart = .notBack
        XCTAssertEqual(mac.restoreAll(), [.locationServices])
        XCTAssertTrue(mac.file)
        mac.restart = .restarted
        XCTAssertEqual(mac.restoreAll(), [])
    }

    /// Unticking the fix is the same step as restoring it: the write stands, and the mark that
    /// the fix never took is kept in the state, because what is wanted drops the status before
    /// the pass that takes the fix back reads it, and the helper may be started in between.
    func testAFixThatNeverTookIsRememberedWhenItStopsBeingWanted() throws {
        var mac = try left030(restart: .refused)
        XCTAssertFalse(mac.state.locationNeverTook)
        mac.state.setWanted([])
        XCTAssertNil(mac.state.status[.locationServicesOff])
        XCTAssertTrue(mac.state.locationNeverTook)
        mac.state.setWanted([])     // restoreAll says it twice
        XCTAssertTrue(mac.state.locationNeverTook, "no status says nothing new")
        let saved = try JSONDecoder().decode(HelperFixState.self, from: JSONEncoder().encode(mac.state))
        XCTAssertEqual(saved, mac.state)
        XCTAssertTrue(saved.locationNeverTook, "it outlives the helper, as the mark that a restart is owed does")

        // Each status the fix can stand at when it is given up.
        for status in FixStatus.allCases {
            var state = HelperFixState()
            state.setWanted(only)
            state.status[.locationServicesOff] = status
            state.setWanted([.genericComputerName])
            XCTAssertEqual(state.locationNeverTook, status == .pending || status == .cannotOnThisMac, status.rawValue)
            // Seen to take since, and given up again: the mark goes.
            state.setWanted(only + [.genericComputerName])
            XCTAssertEqual(state.locationNeverTook, status == .pending || status == .cannotOnThisMac, "wanting it again says nothing")
            state.status[.locationServicesOff] = .applied
            state.setWanted([])
            XCTAssertFalse(state.locationNeverTook)
        }
        // A fix that stays wanted keeps its status and sets no mark.
        var kept = HelperFixState()
        kept.setWanted(only)
        kept.status[.locationServicesOff] = .cannotOnThisMac
        kept.setWanted(only + [.ipconfigVerboseOff])
        XCTAssertFalse(kept.locationNeverTook)
        XCTAssertEqual(kept.status[.locationServicesOff], .cannotOnThisMac)
        // A state written before the mark existed has none.
        let old = Data(#"{"wanted":[],"status":{},"cityKeysReturned":false,"locationRestartOwed":true}"#.utf8)
        XCTAssertFalse(try JSONDecoder().decode(HelperFixState.self, from: old).locationNeverTook)

        // The untick itself, with the helper started again before the pass.
        mac.state = saved
        mac.runFixes(.start, now: t0)
        XCTAssertTrue(mac.file, "the original, which is what locationd holds")
        XCTAssertEqual(mac.writes, [true])
        XCTAssertTrue(mac.state.locationRestartOwed)
        XCTAssertFalse(mac.state.locationNeverTook, "the write that never took is no longer in the file")
        XCTAssertNotNil(mac.originals.locationServices)
    }

    /// A fix that did take is taken back as before: the file agreed with locationd, so a write
    /// whose restart stops nothing is undone, and the step is tried again at the next pass.
    func testAFixThatTookIsStillUndoneWhereNothingCouldBeStopped() {
        for outcome in nothingStopped {
            var mac = Mac(file: true, locationd: true, restart: .restarted)
            mac.apply(only, now: t0)
            mac.heartbeat(now: t0 + 1)
            XCTAssertEqual(mac.state.status[.locationServicesOff], .applied)
            XCTAssertFalse(mac.locationd)

            mac.restart = outcome
            XCTAssertEqual(mac.restoreAll(), [.locationServices], outcome.rawValue)
            XCTAssertFalse(mac.state.locationNeverTook)
            XCTAssertFalse(mac.file, "undone: the file says what locationd holds")
            XCTAssertFalse(mac.locationd)
            XCTAssertFalse(mac.state.locationRestartOwed)
            XCTAssertEqual(mac.writes, [false, true, false])
            mac.restart = .restarted
            XCTAssertEqual(mac.restoreAll(), [])
            XCTAssertTrue(mac.file)
            XCTAssertTrue(mac.locationd)
            XCTAssertNil(mac.originals.locationServices)
        }
    }

    /// Without a status to go by (a helper before this one dropped it at its restore), the agent's
    /// last reading says what locationd holds.
    func testTheAgentsLastReadingSaysWhatLocationdHoldsWhenTheStatusIsGone() throws {
        for agent in [true, false, nil] as [Bool?] {
            var mac = try left030(restart: .refused, agent: agent)
            mac.state = HelperFixState()        // nothing wanted, no status, no mark
            let left = mac.restoreAll()
            XCTAssertEqual(left, [.locationServices])
            XCTAssertEqual(mac.file, agent == true, "on as the agent read them: the write agrees with locationd and stands")
            XCTAssertEqual(mac.state.locationRestartOwed, agent == true)
        }
    }

    // MARK: The fix over a restore whose restart is owed

    /// The mirror: a restore wrote the original back and locationd was not seen to read it (on in
    /// the file, off in locationd, the restart owed). The fix is wanted again, writes "off", can
    /// stop nothing, and undid the write: on in the file under a locationd that holds off.
    func testAFixWrittenOverAnOwedRestoreIsNotUndone() {
        for outcome in nothingStopped {
            var mac = Mac(file: true, locationd: false, restart: outcome)
            mac.originals.keep(\.locationServices, true, at: t0 - 100)
            mac.state.locationRestartOwed = true
            mac.apply(only, now: t0)
            XCTAssertFalse(mac.file, "\(outcome): off, as locationd holds it")
            XCTAssertEqual(mac.writes, [false])
            XCTAssertEqual(mac.state.status[.locationServicesOff], .cannotOnThisMac, "not seen to take: the agent's reading or a restart decides")
            XCTAssertFalse(mac.state.locationRestartOwed, "the original a restore wrote is no longer in the file")
            XCTAssertNil(mac.state.locationWrittenAt)
            // The agent reads them off: applied.
            var seen = mac
            seen.heartbeat(now: t0 + 1)
            XCTAssertEqual(seen.state.status[.locationServicesOff], .applied)
            // No agent: the next start restarts locationd alone, as for any write that was not seen to take.
            mac.restart = .restarted
            mac.runFixes(.start, now: t0 + 60)
            XCTAssertEqual(mac.writes, [false])
            XCTAssertEqual(mac.state.status[.locationServicesOff], .pending)
            XCTAssertEqual(mac.state.locationWrittenAt, t0 + 60)
        }
        // Nothing owed: the file agreed with locationd, and the write is undone as before.
        var mac = Mac(file: true, locationd: true, restart: .refused)
        mac.apply(only, now: t0)
        XCTAssertTrue(mac.file)
        XCTAssertEqual(mac.writes, [false, true])
        XCTAssertEqual(mac.state.status[.locationServicesOff], .cannotOnThisMac)
    }

    /// Round and round from the state 0.3.0 left, on a Mac whose locationd cannot be restarted until
    /// the end: unticked, ticked, restored. No pass leaves the file at a value that neither the
    /// last request nor locationd holds, every pass says that it is not done, and the first
    /// restart that works finishes whatever was asked last.
    func testNoPassFromTheStateThatWasLeftEndsInADeadEnd() throws {
        var mac = try left030(restart: .refused)
        mac.runFixes(.start, now: t0)

        mac.apply([], now: t0 + 10)                 // unticked
        XCTAssertTrue(mac.file)
        XCTAssertTrue(mac.state.locationRestartOwed, "not seen to take effect, so the original stays on record")
        XCTAssertNotNil(mac.originals.locationServices)

        mac.apply(only, now: t0 + 20)               // ticked again: over a restore whose restart is owed
        XCTAssertFalse(mac.file, "the fix's value: what was asked last")
        XCTAssertEqual(mac.state.status[.locationServicesOff], .cannotOnThisMac, "and not called applied: locationd holds on")
        XCTAssertFalse(mac.state.locationRestartOwed)
        XCTAssertTrue(mac.locationd)
        XCTAssertEqual(mac.writes, [true, false], "one write for each request, none of them undone")

        XCTAssertEqual(mac.restoreAll(), [.locationServices])   // restored
        XCTAssertTrue(mac.file)
        XCTAssertEqual(mac.writes, [true, false, true])

        // locationd can be restarted at last: the fix, asked for once more, is seen to take, and
        // a restore after it puts everything back and forgets the original.
        mac.restart = .restarted
        mac.apply(only, now: t0 + 40)
        XCTAssertEqual(mac.state.status[.locationServicesOff], .pending)
        XCTAssertFalse(mac.locationd)
        mac.heartbeat(now: t0 + 41)
        XCTAssertEqual(mac.state.status[.locationServicesOff], .applied)
        XCTAssertEqual(mac.restoreAll(), [])
        XCTAssertTrue(mac.file)
        XCTAssertTrue(mac.locationd)
        XCTAssertNil(mac.originals.locationServices)
        XCTAssertFalse(mac.state.locationRestartOwed)
        XCTAssertFalse(mac.state.locationNeverTook)
    }

    // MARK: The decisions by themselves

    func testWhetherTheFileIsAheadOfLocationd() {
        func ahead(restoring: Bool, writing: Bool, owed: Bool = false, neverTook: Bool = false, agent: Bool? = nil) -> Bool {
            LocationWrite.fileAhead(restoring: restoring, writing: writing, restartOwed: owed, neverTook: neverTook, agentReading: agent)
        }
        // The fix: only a restore's write that locationd was not seen to read.
        XCTAssertTrue(ahead(restoring: false, writing: false, owed: true))
        XCTAssertFalse(ahead(restoring: false, writing: false))
        XCTAssertFalse(ahead(restoring: false, writing: false, neverTook: true), "that write is not in the file any more: it reads on")
        XCTAssertFalse(ahead(restoring: false, writing: false, agent: false),
                       "the agent's last reading may be from before it stopped: off by it is not what the fix goes by")
        // Taking it back: a fix never seen to take, or the agent reading what is being written.
        XCTAssertTrue(ahead(restoring: true, writing: true, neverTook: true))
        XCTAssertTrue(ahead(restoring: true, writing: true, agent: true))
        XCTAssertTrue(ahead(restoring: true, writing: true, neverTook: true, agent: false))
        XCTAssertFalse(ahead(restoring: true, writing: true))
        XCTAssertFalse(ahead(restoring: true, writing: true, agent: false))
        XCTAssertFalse(ahead(restoring: true, writing: true, owed: true), "read as the helper's value again, the mark is void")
        XCTAssertFalse(ahead(restoring: true, writing: false, agent: true))
        XCTAssertTrue(ahead(restoring: true, writing: false, agent: false))
    }

    func testAWriteOverAFileThatWasAheadStandsWhereNothingCouldBeStopped() {
        for outcome in LocationdRestart.Outcome.allCases {
            var undone = 0
            let result = LocationWrite.finish(restart: outcome, fileAhead: true) {
                undone += 1
                return true
            }
            XCTAssertEqual(undone, 0, "\(outcome): never written back to a value locationd does not hold")
            switch outcome {
            case .restarted, .notRunning: XCTAssertEqual(result, .tookEffect)
            case .notBack: XCTAssertEqual(result, .awaitsLocationd)
            case .unknown, .notLocationd, .refused: XCTAssertEqual(result, .standsUnread, outcome.rawValue)
            }
        }
        let stands = LocationWrite.Result.standsUnread
        XCTAssertTrue(stands.inFile)
        XCTAssertFalse(stands.made, "nothing shows that it took effect")
        XCTAssertTrue(stands.restartOwed)
        // For the fix it is a write that did not take until somebody sees otherwise; for the
        // restore, a restart that is owed.
        let verdict = HelperFixes.locationAfterRun(.applied, before: nil, did: .wrote(stands))
        XCTAssertEqual(verdict.status, .cannotOnThisMac)
        XCTAssertFalse(verdict.written)
        XCTAssertTrue(HelperFixes.restartOwed(afterRestore: .wrote(stands), before: false))
    }

    func testWhatARestorePassDidAboutLocationServicesIsTakenIn() {
        // The mark that a restart is owed, as `restartOwed(afterRestore:)` says; the mark that
        // the fix never took, until a write of the restore's stands in the file.
        for owed in [true, false] {
            for neverTook in [true, false] {
                var attempts: [LocationAttempt] = [.nothing]
                attempts += LocationWrite.Result.allCases.map(LocationAttempt.wrote)
                attempts += LocationdRestart.Outcome.allCases.map(LocationAttempt.restartedAlone)
                for did in attempts {
                    var state = HelperFixState()
                    state.locationRestartOwed = owed
                    state.locationNeverTook = neverTook
                    let before = state
                    let changed = state.tookBack(did)
                    XCTAssertEqual(state.locationRestartOwed, HelperFixes.restartOwed(afterRestore: did, before: owed), "\(did)")
                    var inFile = false
                    if case .wrote(let result) = did { inFile = result.inFile }
                    XCTAssertEqual(state.locationNeverTook, neverTook && !inFile, "\(did)")
                    XCTAssertEqual(changed, state != before, "\(did): saved only when something changed")
                }
            }
        }
    }

    // MARK: A file that reads off with an original on record

    /// The finding as reported: off in the file, on in locationd, the original on record, and no
    /// status (a restore or an untick dropped it, and its restart stopped nothing). The fix is
    /// wanted again while no agent reports: nothing was planned, nothing restarted, and the fix
    /// read "applied" by the file's word with Location Services on.
    func testAFileThatReadsOffOverAnOriginalOnRecordIsNotTheMacAsItWasFound() throws {
        for outcome in LocationdRestart.Outcome.allCases {
            var mac = try left030(restart: outcome)
            mac.state = HelperFixState()        // what a helper before this one left after its restore
            XCTAssertNil(mac.agent)
            mac.apply(only, now: t0)
            XCTAssertEqual(mac.writes, [], "the file reads as wanted")
            XCTAssertEqual(mac.restarts, 1, "\(outcome): the off in the file is the helper's own write, and nobody saw it take")
            if nothingStopped.contains(outcome) {
                XCTAssertEqual(mac.state.status[.locationServicesOff], .cannotOnThisMac, outcome.rawValue)
                XCTAssertTrue(mac.locationd)
            } else {
                XCTAssertEqual(mac.state.status[.locationServicesOff], .pending, outcome.rawValue)
                XCTAssertEqual(mac.state.locationWrittenAt, t0)
                XCTAssertFalse(mac.locationd)
                mac.heartbeat(now: t0 + 1)
                XCTAssertEqual(mac.state.status[.locationServicesOff], .applied)
            }
            // Once it has a status, the usual rules: nothing is restarted at every request.
            let restarts = mac.restarts
            if mac.state.status[.locationServicesOff] == .applied {
                mac.apply(only, now: t0 + 100)
                XCTAssertEqual(mac.restarts, restarts)
            }
        }
        // Nothing on record: off is how the helper found the Mac, and nothing is restarted.
        var found = Mac(file: false, locationd: false, restart: .restarted)
        found.apply(only, now: t0)
        XCTAssertEqual(found.restarts, 0)
        XCTAssertEqual(found.state.status[.locationServicesOff], .applied)
        XCTAssertNil(found.originals.locationServices)
    }
}
