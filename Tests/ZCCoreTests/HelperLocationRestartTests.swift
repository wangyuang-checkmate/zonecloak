import XCTest
@testable import ZCCore

/// Location Services and locationd's restart (review of 0.3.1, BRANCH-HELPER-1 to 3): the file reads
/// as written whether or not locationd knows, so what a run did decides where the fix stands and
/// whether its original may be forgotten, and a write locationd never took up is finished later by a
/// restart alone. The runs are replayed as Fixes.swift composes them: read, plan, carry out, read
/// again, `HelperFixState.take`; for the restore, `settled`, `notBack` and the mark that a restart
/// is owed.
final class HelperLocationRestartTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let nothingStopped: [LocationdRestart.Outcome] = [.unknown, .notLocationd, .refused]

    /// A Mac before any fix: Location Services on and a personal name. Nothing else for a fix to do.
    private var mac: FixFacts {
        FixFacts(locationServices: true, cityKeys: [:], networkServices: [], uplinkHasIPv4: true,
                 names: FixFacts.Names(computerName: "Anna's MacBook Pro", localHostName: "Annas-MacBook-Pro", hostName: nil),
                 modelFamily: "MacBook Pro", ipconfigVerbose: false)
    }

    private let both: Set<FixID> = [.locationServicesOff, .genericComputerName]

    private func named(_ facts: FixFacts, generic: Bool) -> FixFacts {
        var out = facts
        out.names = generic ? FixFacts.Names(computerName: "MacBook Pro", localHostName: "MacBook-Pro", hostName: "MacBook-Pro") : mac.names
        return out
    }

    /// One run of the fixes as Fixes.swift composes it: the names' steps always take; what the
    /// Location Services step comes to is `write` (`nil`: the file read off, no step), or a
    /// restart alone comes to `restartAlone`. Returns the log's lines and the Mac as it reads once
    /// the run is over.
    private func run(_ state: inout HelperFixState, from facts: FixFacts, wanted: Set<FixID>, write: LocationWrite.Result?,
                     restartAlone: LocationdRestart.Outcome? = nil, agent: Bool? = nil, at now: Timestamp) -> (lines: [String], after: FixFacts) {
        let steps = FixPlan.plan(current: facts, wanted: wanted, exitCountry: nil)
        let blockers = FixPlan.blockers(current: facts, wanted: wanted, exitCountry: nil)
        var carried = steps.filter { $0.fix != .locationServicesOff }
        var location = LocationAttempt.nothing
        var after = named(facts, generic: wanted.contains(.genericComputerName) || facts.names?.computerName == "MacBook Pro")
        if let step = steps.first(where: { $0.fix == .locationServicesOff }) {
            let result = write ?? .notWritten
            location = .wrote(result)
            if result.made { carried.append(step) }
            if result.inFile { after.locationServices = false }
        }
        if let outcome = restartAlone { location = .restartedAlone(outcome) }
        // Read again only when something was carried out, as the helper does.
        let reread = carried.isEmpty ? facts : after
        let remaining = FixPlan.plan(current: reread, wanted: wanted, exitCountry: nil)
        let taken = HelperFixRun(tried: wanted, planned: wanted, statusBefore: state.status, steps: steps, remaining: remaining,
                                 blockers: blockers, carriedOut: carried, location: location, ipv6OnRecord: false, agentReading: agent)
        return (state.take(taken, now: now), after)
    }

    private func wanting(_ fixes: Set<FixID>) -> HelperFixState {
        var state = HelperFixState()
        state.setWanted(Array(fixes))
        return state
    }

    // MARK: BRANCH-HELPER-1: a write and its restart

    func testAWriteThatTookIsJudgedByTheRestartAndUndoneWhereNothingWasStopped() {
        for outcome in LocationdRestart.Outcome.allCases {
            for undoWorks in [true, false] {
                var undone = 0
                // The file agreed with locationd before the write (ahead of it: HelperLocationAheadTests).
                let result = LocationWrite.finish(restart: outcome, fileAhead: false) {
                    undone += 1
                    return undoWorks
                }
                switch outcome {
                case .restarted, .notRunning:
                    XCTAssertEqual(result, .tookEffect, outcome.rawValue)
                    XCTAssertEqual(undone, 0, "a write that takes effect stands")
                case .notBack:
                    XCTAssertEqual(result, .awaitsLocationd)
                    XCTAssertEqual(undone, 0, "locationd was stopped: it reads the file when it starts")
                case .unknown, .notLocationd, .refused:
                    XCTAssertEqual(result, undoWorks ? .undone : .notUndone, outcome.rawValue)
                    XCTAssertEqual(undone, 1, "locationd runs on with the old setting: the file is put back to it, once")
                }
            }
        }
        XCTAssertEqual(LocationdRestart.Outcome.allCases.filter(\.nothingStopped), nothingStopped)
        XCTAssertTrue(LocationdRestart.Outcome.allCases.allSatisfy { !($0.takesEffect && $0.nothingStopped) })
    }

    func testWhatAWriteCameToSaysWhatTheFileHoldsAndWhatIsOwed() {
        typealias Result = LocationWrite.Result
        XCTAssertEqual(Result.allCases.filter(\.inFile), [.tookEffect, .awaitsLocationd, .notUndone, .standsUnread])
        XCTAssertEqual(Result.allCases.filter(\.made), [.tookEffect, .awaitsLocationd])
        XCTAssertEqual(Result.allCases.filter(\.restartOwed), [.awaitsLocationd, .notUndone, .standsUnread])
        // Nothing made that is not in the file; nothing owed that is not in the file.
        XCTAssertTrue(Result.allCases.allSatisfy { $0.inFile || (!$0.made && !$0.restartOwed) })
        for result in Result.allCases {
            let text = result.logText
            XCTAssertFalse(text.isEmpty)
            XCTAssertNil(text.rangeOfCharacter(from: .decimalDigits), "no value in the log: \(text)")
            XCTAssertEqual(HelperLogText.line(text), text)
        }
    }

    /// The finding as reported: the write took, the restart did not, the generic name was carried
    /// out in the same run, so the facts were read again and the file read off: "applied" for good,
    /// with Location Services on and no one-click way in the window.
    func testAFailedRestartNeverReadsAppliedWhateverElseTheRunCarriedOut() {
        for result in LocationWrite.Result.allCases where !result.made {
            for others: Set<FixID> in [both, [.locationServicesOff]] {
                var state = wanting(others)
                let done = run(&state, from: mac, wanted: others, write: result, at: t0)
                XCTAssertEqual(state.status[.locationServicesOff], .cannotOnThisMac, "\(result) \(others.count)")
                XCTAssertNil(state.locationWrittenAt)
                XCTAssertTrue(done.lines.contains("fix locationServicesOff: cannotOnThisMac"))
                XCTAssertEqual(state.report[.locationServicesOff], .cannotOnThisMac, "what the window's one-click way goes by")
                if others.contains(.genericComputerName) { XCTAssertEqual(state.status[.genericComputerName], .applied) }
                // The agent reading them on changes nothing; reading them off (turned off by hand) does.
                XCTAssertNil(HelperFixes.locationCheck(current: state.status[.locationServicesOff], writtenAt: state.locationWrittenAt,
                                                       agentReading: true, now: t0 + 60))
                XCTAssertEqual(HelperFixes.locationCheck(current: state.status[.locationServicesOff], writtenAt: state.locationWrittenAt,
                                                         agentReading: false, now: t0 + 60), .applied)
            }
        }
        // Undone, the file reads on again: the next start plans the step again.
        var state = wanting(both)
        let undone = run(&state, from: mac, wanted: both, write: .undone, at: t0)
        XCTAssertEqual(undone.after.locationServices, true)
        XCTAssertEqual(FixPlan.plan(current: undone.after, wanted: both, exitCountry: nil).map(\.target), [.locationServices])
        _ = run(&state, from: undone.after, wanted: both, write: .tookEffect, at: t0 + 100)
        XCTAssertEqual(state.status[.locationServicesOff], .pending)
        XCTAssertEqual(state.locationWrittenAt, t0 + 100)
    }

    /// Stopped and seen back, or stopped and not seen back in time: written, and the agent's
    /// reading decides within ten seconds of the write.
    func testAWriteThatWasMadeWaitsForTheAgentsReading() {
        for result in [LocationWrite.Result.tookEffect, .awaitsLocationd] {
            var state = wanting(both)
            state.status[.locationServicesOff] = .cannotOnThisMac
            state.locationRestartOwed = true
            _ = run(&state, from: mac, wanted: both, write: result, at: t0)
            XCTAssertEqual(state.status[.locationServicesOff], .pending, result.rawValue)
            XCTAssertEqual(state.locationWrittenAt, t0)
            XCTAssertFalse(state.locationRestartOwed, "the original a restore wrote is no longer in the file")
            XCTAssertEqual(HelperFixes.locationCheck(current: .pending, writtenAt: state.locationWrittenAt, agentReading: false, now: t0 + 3), .applied)
            XCTAssertEqual(HelperFixes.locationCheck(current: .pending, writtenAt: state.locationWrittenAt, agentReading: true, now: t0 + 11),
                           .cannotOnThisMac)
        }
        // A write that was undone leaves what a restore owed as it was: the file is as before.
        var state = wanting(both)
        state.locationRestartOwed = true
        _ = run(&state, from: mac, wanted: both, write: .undone, at: t0)
        XCTAssertTrue(state.locationRestartOwed)
    }

    func testARunThatTakesInItsFixesKeepsWhatItDidBefore() {
        // The other fixes stand as `status` says; IPv6 waits or stands by the record; a city that came back is noted.
        var state = wanting([.cityKeysRemoved, .ipv6OffOnPhysical, .ipconfigVerboseOff])
        state.status = [.cityKeysRemoved: .applied]
        let city = FixStep(fix: .cityKeysRemoved, target: .cityKey(FixFacts.CityKey(scope: .anyUser, name: "x")), original: .blob(Data("c".utf8)),
                           value: .absent)
        let taken = HelperFixRun(tried: [.cityKeysRemoved, .ipv6OffOnPhysical, .ipconfigVerboseOff], planned: [.cityKeysRemoved, .ipconfigVerboseOff],
                                 statusBefore: state.status, steps: [city], remaining: [],
                                 blockers: [FixBlocker(fix: .ipconfigVerboseOff, reason: .unreadable)], carriedOut: [city], location: .nothing,
                                 ipv6OnRecord: false)
        let lines = state.take(taken, now: t0)
        XCTAssertEqual(state.status, [.cityKeysRemoved: .applied, .ipv6OffOnPhysical: .pending, .ipconfigVerboseOff: .cannotOnThisMac])
        XCTAssertTrue(state.cityKeysReturned)
        XCTAssertEqual(lines, ["a stored city came back and was removed again", "fix ipv6OffOnPhysical: pending",
                               "fix ipconfigVerboseOff: cannotOnThisMac"])
        var applied = taken
        applied.ipv6OnRecord = true
        _ = state.take(applied, now: t0)
        XCTAssertEqual(state.status[.ipv6OffOnPhysical], .applied)
        // Only the fixes the run tried are touched.
        var other = wanting([.locationServicesOff, .ipconfigVerboseOff])
        other.status = [.locationServicesOff: .cannotOnThisMac]
        other.locationWrittenAt = t0
        XCTAssertEqual(other.take(HelperFixRun(tried: [], planned: [], statusBefore: [:], steps: [], remaining: [], blockers: [], carriedOut: [],
                                               location: .wrote(.tookEffect), ipv6OnRecord: false), now: t0 + 5), [])
        XCTAssertEqual(other.status, [.locationServicesOff: .cannotOnThisMac])
        XCTAssertEqual(other.locationWrittenAt, t0)
    }

    // MARK: BRANCH-HELPER-1: the restore

    /// The record after both fixes took, and the Mac as it reads then.
    private func fixedMac() -> (originals: HelperOriginals, facts: FixFacts) {
        let steps = FixPlan.plan(current: mac, wanted: both, exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: mac, in: &originals, at: t0)
        var fixed = named(mac, generic: true)
        fixed.locationServices = false
        return (originals, fixed)
    }

    /// One restore pass as takeBack and restoreFixes compose it. The names' steps always take;
    /// Location Services come to `write`, or a restart alone comes to `restartAlone`. Returns what
    /// is not back, and asserts that a restart alone is made exactly when the test says so.
    private func restorePass(_ originals: inout HelperOriginals, owed: inout Bool, facts: inout FixFacts, write: LocationWrite.Result = .tookEffect,
                             restartAlone: LocationdRestart.Outcome? = nil, line: UInt = #line) -> [FixTarget] {
        let record = HelperFixes.fixRecord(originals: originals, current: facts)
        let restore = FixPlan.restore(record: record, current: facts)
        var location = LocationAttempt.nothing
        var after = facts
        var done = 0
        for step in restore.steps {
            if step.target == .locationServices {
                location = .wrote(write)
                if write.inFile { after.locationServices = true }
                if write.made { done += 1 }
            } else {
                after = named(after, generic: false)
                done += 1
            }
        }
        let alone = HelperFixes.restoreRestartsLocationd(owed: owed, record: record, current: facts)
        XCTAssertEqual(alone, restartAlone != nil, "a restart alone", line: line)
        if alone, let outcome = restartAlone { location = .restartedAlone(outcome) }
        // Read again only when a step was made, as the helper does.
        if done > 0 { facts = after }
        owed = HelperFixes.restartOwed(afterRestore: location, before: owed)
        HelperFixes.forget(HelperFixes.settled(record: record, current: facts, locationRestartOwed: owed), remaining: record, in: &originals)
        let left = HelperFixes.notBack(record: HelperFixes.fixRecord(originals: originals, current: facts), current: facts,
                                       locationRestartOwed: owed)
        facts = after
        return left
    }

    /// The finding as reported: the names were put back in the same pass, so the facts were read
    /// again, the file read as the original, the original was forgotten and the restore said
    /// "restored" while locationd still held the helper's value.
    func testARestoreKeepsTheOriginalUntilLocationdHasReadIt() {
        for write in [LocationWrite.Result.awaitsLocationd, .notUndone, .standsUnread] {
            var (originals, facts) = fixedMac()
            var owed = false
            let left = restorePass(&originals, owed: &owed, facts: &facts, write: write)
            XCTAssertEqual(left, [.locationServices], "\(write): not back, so the uninstaller keeps the helper and its record")
            XCTAssertTrue(owed)
            XCTAssertEqual(originals.locationServices?.value, true, "still on record")
            XCTAssertNil(originals.computerName, "what is back is forgotten as ever")
            XCTAssertEqual(facts.locationServices, true, "the file reads as the original all the while")

            // The next pass writes nothing: it restarts locationd alone, and forgets once that took effect.
            var again = restorePass(&originals, owed: &owed, facts: &facts, restartAlone: .refused)
            XCTAssertEqual(again, [.locationServices])
            XCTAssertTrue(owed)
            XCTAssertNotNil(originals.locationServices)
            again = restorePass(&originals, owed: &owed, facts: &facts, restartAlone: .notBack)
            XCTAssertEqual(again, [.locationServices], "stopped but not seen back: not yet")
            again = restorePass(&originals, owed: &owed, facts: &facts, restartAlone: .restarted)
            XCTAssertEqual(again, [])
            XCTAssertFalse(owed)
            XCTAssertNil(originals.locationServices)
        }
    }

    func testARestoreWhoseWriteWasUndoneOrNeverMadeTriesTheStepAgain() {
        for write in [LocationWrite.Result.undone, .notWritten] {
            var (originals, facts) = fixedMac()
            var owed = false
            XCTAssertEqual(restorePass(&originals, owed: &owed, facts: &facts, write: write), [.locationServices], write.rawValue)
            XCTAssertFalse(owed, "the file holds the helper's value, as locationd does")
            XCTAssertEqual(facts.locationServices, false)
            XCTAssertEqual(originals.locationServices?.value, true)
            XCTAssertEqual(restorePass(&originals, owed: &owed, facts: &facts, write: .tookEffect), [])
            XCTAssertNil(originals.locationServices)
            XCTAssertEqual(facts.locationServices, true)
        }
        // And the plain case: everything took.
        var (originals, facts) = fixedMac()
        var owed = false
        XCTAssertEqual(restorePass(&originals, owed: &owed, facts: &facts), [])
        XCTAssertEqual(originals, HelperOriginals())
        XCTAssertFalse(owed)
    }

    func testARestartIsOwedOnlyWhileTheOriginalStandsUnreadInTheFile() {
        let (originals, fixed) = fixedMac()
        let record = HelperFixes.fixRecord(originals: originals, current: fixed)
        var back = fixed
        back.locationServices = true
        XCTAssertTrue(HelperFixes.restoreRestartsLocationd(owed: true, record: record, current: back))
        XCTAssertFalse(HelperFixes.restoreRestartsLocationd(owed: false, record: record, current: back), "back by itself: only forgotten")
        XCTAssertFalse(HelperFixes.restoreRestartsLocationd(owed: true, record: record, current: fixed), "the helper's value again: the usual step")
        var unread = fixed
        unread.locationServices = nil
        XCTAssertFalse(HelperFixes.restoreRestartsLocationd(owed: true, record: record, current: unread))
        XCTAssertFalse(HelperFixes.restoreRestartsLocationd(owed: true, record: record, current: back, fixes: [.genericComputerName]),
                       "not among the fixes taken back")
        XCTAssertTrue(HelperFixes.restoreRestartsLocationd(owed: true, record: record, current: back, fixes: [.locationServicesOff]))
        XCTAssertFalse(HelperFixes.restoreRestartsLocationd(owed: true, record: FixRecord(), current: back), "nothing on record")

        XCTAssertTrue(HelperFixes.restartOwed(afterRestore: .nothing, before: true))
        XCTAssertFalse(HelperFixes.restartOwed(afterRestore: .nothing, before: false))
        for result in LocationWrite.Result.allCases {
            XCTAssertEqual(HelperFixes.restartOwed(afterRestore: .wrote(result), before: true), result.restartOwed, result.rawValue)
            XCTAssertEqual(HelperFixes.restartOwed(afterRestore: .wrote(result), before: false), result.restartOwed, result.rawValue)
        }
        for outcome in LocationdRestart.Outcome.allCases {
            XCTAssertEqual(HelperFixes.restartOwed(afterRestore: .restartedAlone(outcome), before: true), !outcome.takesEffect, outcome.rawValue)
        }

        // What is settled and what is not back, with and without the mark.
        XCTAssertTrue(HelperFixes.settled(record: record, current: back).contains(.locationServices))
        XCTAssertFalse(HelperFixes.settled(record: record, current: back, locationRestartOwed: true).contains(.locationServices))
        XCTAssertEqual(HelperFixes.notBack(record: record, current: back, locationRestartOwed: false), [.computerName, .localHostName, .hostName])
        XCTAssertEqual(HelperFixes.notBack(record: record, current: back, locationRestartOwed: true),
                       [.locationServices, .computerName, .localHostName, .hostName])
        XCTAssertEqual(HelperFixes.notBack(record: record, current: fixed, locationRestartOwed: true),
                       [.locationServices, .computerName, .localHostName, .hostName], "named once")
        XCTAssertEqual(HelperFixes.notBack(record: record, current: unread, locationRestartOwed: true),
                       [.computerName, .localHostName, .hostName, .locationServices], "unreadable is not back either")
        XCTAssertEqual(HelperFixes.notBack(record: record, current: back, fixes: [.genericComputerName], locationRestartOwed: true),
                       [.computerName, .localHostName, .hostName], "only what was asked to go back")
    }

    func testTheMarkThatARestartIsOwedOutlivesWhatIsWantedAndTheHelper() throws {
        var state = HelperFixState.initial
        XCTAssertFalse(state.locationRestartOwed)
        state.locationRestartOwed = true
        state.setWanted([])     // a restore wants nothing
        XCTAssertTrue(state.locationRestartOwed)
        let decoded = try JSONDecoder().decode(HelperFixState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded, state)
        XCTAssertTrue(decoded.locationRestartOwed)
        // A state 0.3.0 wrote has no such mark.
        let old = Data(#"{"wanted":["locationServicesOff"],"status":{"locationServicesOff":"cannotOnThisMac"},"cityKeysReturned":false}"#.utf8)
        XCTAssertFalse(try JSONDecoder().decode(HelperFixState.self, from: old).locationRestartOwed)
    }

    // MARK: BRANCH-HELPER-2: a write that landed without a restart

    func testAFixWhoseFileReadsOffAndWasNeverSeenToTakeGetsARestartAlone() {
        func alone(_ scope: HelperFixScope = .start, tried: Set<FixID> = [.locationServicesOff], steps: [FixStep] = [],
                   status: FixStatus? = .cannotOnThisMac, onRecord: Bool = false, agent: Bool? = nil, file: Bool? = false) -> Bool {
            HelperFixes.restartsLocationdAlone(scope: scope, tried: tried, steps: steps, status: status, originalOnRecord: onRecord,
                                               agentReading: agent, file: file)
        }
        XCTAssertTrue(alone(), "what 0.3.0 left: written, its restart refused, found impossible")
        XCTAssertTrue(alone(.admin))
        XCTAssertTrue(alone(status: .pending), "the check was under way when the helper stopped")
        XCTAssertTrue(alone(agent: true))
        XCTAssertTrue(alone(status: .applied, agent: true), "the agent reads them on while the file reads off")
        XCTAssertTrue(alone(status: nil, agent: true))
        // The checks after a zone change and of the network restart nothing: a fix is never looped.
        XCTAssertFalse(alone(.cities))
        XCTAssertFalse(alone(.ipv6))
        XCTAssertFalse(alone(tried: [.genericComputerName]), "not wanted")
        XCTAssertFalse(alone(agent: false), "off as the agent reads them: it took effect")
        XCTAssertFalse(alone(status: .pending, agent: false))
        XCTAssertFalse(alone(status: .applied), "seen to take before")
        XCTAssertFalse(alone(status: nil), "never tried: the Mac as the helper found it")
        XCTAssertFalse(alone(status: .notWanted))
        // An original on record makes the "off" in the file the helper's own write: with no status
        // (dropped when the fix was unticked or everything restored) nobody saw it take, as when
        // it stands as pending. (Second review round: it read "applied" by the file's word.)
        XCTAssertTrue(alone(status: nil, onRecord: true), "the helper's own write, and never seen to take")
        XCTAssertTrue(alone(.admin, status: nil, onRecord: true))
        XCTAssertTrue(alone(status: nil, onRecord: true, agent: true))
        XCTAssertFalse(alone(status: nil, onRecord: true, agent: false), "off as the agent reads them: it took effect")
        XCTAssertFalse(alone(status: .applied, onRecord: true), "seen to take: the usual state of a fix that stands")
        XCTAssertFalse(alone(status: .notWanted, onRecord: true))
        XCTAssertFalse(alone(.cities, status: nil, onRecord: true))
        XCTAssertFalse(alone(tried: [.genericComputerName], status: nil, onRecord: true))
        XCTAssertFalse(alone(status: nil, onRecord: true, file: true))
        XCTAssertFalse(alone(status: nil, onRecord: true, file: nil))
        XCTAssertFalse(alone(steps: [FixStep(fix: .locationServicesOff, target: .locationServices, original: .flag(true), value: .flag(false))],
                             status: nil, onRecord: true))
        // The record changes nothing where the status or the agent decided already.
        for status in [FixStatus.pending, .cannotOnThisMac] { XCTAssertTrue(alone(status: status, onRecord: true)) }
        XCTAssertFalse(alone(file: true), "on in the file: the step writes and restarts")
        XCTAssertFalse(alone(file: nil), "the file cannot be read: CoreLocation's word is the effect, and nothing was written there")
        let step = FixStep(fix: .locationServicesOff, target: .locationServices, original: .flag(true), value: .flag(false))
        XCTAssertFalse(alone(steps: [step]), "a planned step restarts by itself")
        // The file is read only when a restart is owed by everything else.
        var read = 0
        func file() -> Bool? {
            read += 1
            return false
        }
        _ = HelperFixes.restartsLocationdAlone(scope: .cities, tried: [.locationServicesOff], steps: [], status: .cannotOnThisMac,
                                               originalOnRecord: true, agentReading: true, file: file())
        _ = HelperFixes.restartsLocationdAlone(scope: .start, tried: [.locationServicesOff], steps: [], status: .applied,
                                               originalOnRecord: true, agentReading: nil, file: file())
        _ = HelperFixes.restartsLocationdAlone(scope: .start, tried: [.locationServicesOff], steps: [], status: nil,
                                               originalOnRecord: false, agentReading: nil, file: file())
        XCTAssertEqual(read, 0)
        _ = HelperFixes.restartsLocationdAlone(scope: .start, tried: [.locationServicesOff], steps: [], status: .pending,
                                               originalOnRecord: false, agentReading: nil, file: file())
        XCTAssertEqual(read, 1)
        _ = HelperFixes.restartsLocationdAlone(scope: .start, tried: [.locationServicesOff], steps: [], status: nil,
                                               originalOnRecord: true, agentReading: nil, file: file())
        XCTAssertEqual(read, 2)
    }

    /// The finding as reported: 0.3.0 wrote the file, its restart was refused, the fix stood as
    /// impossible. 0.3.1 read the file as off at every start, planned nothing and restarted nothing.
    func testAWriteThatLandedWithoutARestartIsFinishedAtTheNextStart() throws {
        let left = Data(#"{"wanted":["locationServicesOff","genericComputerName"],"status":{"locationServicesOff":"cannotOnThisMac","genericComputerName":"applied"},"cityKeysReturned":false}"#.utf8)
        var landed = named(mac, generic: true)
        landed.locationServices = false
        XCTAssertEqual(FixPlan.plan(current: landed, wanted: both, exitCountry: nil), [], "nothing is planned: the file reads as wanted")

        for outcome in LocationdRestart.Outcome.allCases {
            var state = try JSONDecoder().decode(HelperFixState.self, from: left)
            let tried = HelperFixes.tryable(scope: .start, wanted: state.wanted, status: state.status)
            XCTAssertTrue(HelperFixes.restartsLocationdAlone(scope: .start, tried: tried, steps: [], status: state.status[.locationServicesOff],
                                                            originalOnRecord: true, agentReading: nil, file: landed.locationServices))
            let lines = run(&state, from: landed, wanted: both, write: nil, restartAlone: outcome, at: t0).lines
            if nothingStopped.contains(outcome) {
                XCTAssertEqual(state.status[.locationServicesOff], .cannotOnThisMac, outcome.rawValue)
                XCTAssertNil(state.locationWrittenAt)
                XCTAssertEqual(lines, [])
            } else {
                XCTAssertEqual(state.status[.locationServicesOff], .pending, outcome.rawValue)
                XCTAssertEqual(state.locationWrittenAt, t0, "the agent's reading decides from now")
                XCTAssertEqual(lines, ["fix locationServicesOff: pending"])
                XCTAssertEqual(HelperFixes.locationCheck(current: .pending, writtenAt: state.locationWrittenAt, agentReading: false, now: t0 + 2),
                               .applied)
                XCTAssertEqual(HelperFixes.locationCheck(current: .pending, writtenAt: state.locationWrittenAt, agentReading: true, now: t0 + 11),
                               .cannotOnThisMac)
            }
            XCTAssertEqual(state.status[.genericComputerName], .applied)
        }

        // Without a restart the run leaves the verdict to the agent, as before; with one that could
        // stop nothing, a fix that read "applied" while the agent reads them on is impossible now.
        var state = try JSONDecoder().decode(HelperFixState.self, from: left)
        _ = run(&state, from: landed, wanted: both, write: nil, at: t0)
        XCTAssertEqual(state.status[.locationServicesOff], .cannotOnThisMac)
        state.status[.locationServicesOff] = .applied
        _ = run(&state, from: landed, wanted: both, write: nil, restartAlone: .refused, at: t0)
        XCTAssertEqual(state.status[.locationServicesOff], .cannotOnThisMac)
        state.status[.locationServicesOff] = .applied
        _ = run(&state, from: landed, wanted: both, write: nil, agent: false, at: t0)
        XCTAssertEqual(state.status[.locationServicesOff], .applied, "off and seen to take: nothing to do")
        // The file's word alone is no "seen to take" (0.4.4, gap A): with no agent reading, pending.
        _ = run(&state, from: landed, wanted: both, write: nil, at: t0)
        XCTAssertEqual(state.status[.locationServicesOff], .pending)
    }

    func testWhereLocationServicesStandAfterARunGoesByWhatTheRunDid() {
        for found in FixStatus.allCases {
            for before in FixStatus.allCases.map(Optional.some) + [nil] {
                for result in LocationWrite.Result.allCases {
                    let verdict = HelperFixes.locationAfterRun(found, before: before, did: .wrote(result))
                    XCTAssertEqual(verdict.status, result.made ? .pending : .cannotOnThisMac)
                    XCTAssertEqual(verdict.written, result.made)
                }
                for outcome in LocationdRestart.Outcome.allCases {
                    let verdict = HelperFixes.locationAfterRun(found, before: before, did: .restartedAlone(outcome))
                    XCTAssertEqual(verdict.status, outcome.nothingStopped ? .cannotOnThisMac : .pending)
                    XCTAssertEqual(verdict.written, !outcome.nothingStopped)
                }
                XCTAssertFalse(HelperFixes.locationAfterRun(found, before: before, did: .nothing).written)
            }
        }
    }

    // MARK: BRANCH-HELPER-3: locationd in the process table

    private let account: UInt32 = 205

    /// The finding as reported: a running locationd whose path could not be read, or that runs
    /// from another place, counted as "not running", and the step as carried out with nothing
    /// restarted.
    func testARunningProcessThatMightBeLocationdIsNeverNotRunning() {
        func service(_ seen: LocationdRestart.Seen...) -> LaunchctlParse.Service {
            LocationdRestart.service(inTable: seen, accountUID: account)
        }
        let locationd = LocationdRestart.Seen(pid: 389, uid: account, path: "/usr/libexec/locationd")
        XCTAssertEqual(service(locationd), .running(pid: 389))
        XCTAssertEqual(service(), .notRunning, "nothing of that name: launchd starts it when it is asked for")

        XCTAssertEqual(service(LocationdRestart.Seen(pid: 389, uid: account, path: nil)), .unknown, "its path cannot be read")
        XCTAssertEqual(service(LocationdRestart.Seen(pid: 389, uid: account, path: "/usr/libexec/location/locationd")), .unknown, "locationd moved")
        XCTAssertEqual(service(LocationdRestart.Seen(pid: 389, uid: 0, path: "/usr/libexec/locationd")), .unknown,
                       "locationd's program under another account")
        XCTAssertEqual(service(LocationdRestart.Seen(pid: 389, uid: 501, path: nil)), .unknown, "it could be anything")
        XCTAssertEqual(service(locationd, LocationdRestart.Seen(pid: 400, uid: account, path: nil)), .unknown,
                       "one that is locationd and one that may be")

        // A zombie runs nothing; somebody's own program of that name somewhere else is not locationd.
        let zombie = LocationdRestart.Seen(pid: 91, uid: account, path: nil, zombie: true)
        let own = LocationdRestart.Seen(pid: 501, uid: 501, path: "/Users/anna/bin/locationd")
        XCTAssertEqual(service(zombie, own), .notRunning)
        XCTAssertEqual(service(zombie, own, locationd), .running(pid: 389))
        XCTAssertEqual(service(LocationdRestart.Seen(pid: 389, uid: account, path: "/usr/libexec/locationd", zombie: true)), .notRunning)
        XCTAssertEqual(service(LocationdRestart.Seen(pid: 1, uid: account, path: nil)), .notRunning, "never launchd")

        // What "unknown" means for the step: nothing is stopped, so nothing counts as carried out.
        XCTAssertFalse(LocationdRestart.Outcome.unknown.takesEffect)
        XCTAssertTrue(LocationdRestart.Outcome.notRunning.takesEffect)
        // After the kill, a look that cannot tell is not "back".
        XCTAssertFalse(LocationdRestart.isBack(killed: 389, now: service(LocationdRestart.Seen(pid: 400, uid: account, path: nil))))
        XCTAssertTrue(LocationdRestart.isBack(killed: 389, now: service(LocationdRestart.Seen(pid: 389, uid: account, path: nil, zombie: true))))
    }
}
