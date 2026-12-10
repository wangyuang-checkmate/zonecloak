import Darwin
import Foundation
import ZCCore
import ZCMac

/// `zonecloak browser-prefs <action>` (0.4.6, spec §2.5 b; hidden): Chrome's remembered country
/// in the user's Local State, read, removed or put back, for the root helper, which runs this as
/// the user (`sudo -H -u <owner>`) and never writes into a home itself. The protocol is ZCCore's
/// (`BrowserPrefsRequest` on standard input, `BrowserPrefsResponse` on standard output, both strict
/// and bounded); the edits are ZCCore's (`BrowserPrefs.removingChromeCountry`,
/// `restoringChromeCountry`), which keep everything else in the file as Chrome wrote it.
///
/// It refuses to run as root. It opens the file without following a link, only as a regular file
/// of this user's within `BrowserPrefs.maxLocalStateBytes`, and replaces it in one step with the
/// same permissions (`UserFile`). Nothing it reads is printed anywhere but in the answer, and
/// nothing is logged: what goes to standard error is a word of what went wrong.
enum BrowserPrefsCommand {
    static func run(_ arguments: [String]) -> Never {
        guard let action = BrowserPrefsAction(arguments: arguments) else {
            fail("usage: zonecloak browser-prefs <" + BrowserPrefsAction.allCases.map(\.rawValue).joined(separator: "|") + ">")
        }
        // The user's own files, as the user: never root, which would leave root's files in a home.
        guard getuid() != 0, geteuid() != 0 else { fail("browser-prefs: not as root") }
        guard let bytes = standardInput(limit: BrowserPrefs.maxRequestBytes),
              let request = BrowserPrefsRequest(decoding: bytes), request.action == action else {
            fail("browser-prefs: the request is not one this command reads")
        }
        let response = perform(request)
        FileHandle.standardOutput.write(Data(response.encoded()))
        exit(0)
    }

    static func fail(_ word: String) -> Never {
        FileHandle.standardError.write(Data((word + "\n").utf8))
        exit(2)
    }

    /// Standard input to its end, at most `limit` bytes; `nil` for one byte more, or a read that
    /// failed.
    static func standardInput(limit: Int) -> [UInt8]? {
        var bytes: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(STDIN_FILENO, &chunk, chunk.count)
            if count == 0 { return bytes }
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return nil
            }
            bytes += chunk[0..<count]
            guard bytes.count <= limit else { return nil }
        }
    }

    /// Local State in this user's home as the passwd database has it (what `sudo -H` sets $HOME
    /// to); `nil` without a usable home.
    static func localStatePath() -> String? {
        CommandLineTool.passwdHome().map { $0 + "/" + BrowserPrefs.localStatePath }
    }

    static func perform(_ request: BrowserPrefsRequest) -> BrowserPrefsResponse {
        // Chrome writes Local State when it quits: nothing is changed while it runs (the helper
        // looked before asking; this looks again, at its own processes).
        if request.action != .readChromeCountry && chromeRuns() { return BrowserPrefsResponse(outcome: .chromeRunning) }
        guard let path = localStatePath() else { return BrowserPrefsResponse(outcome: .unreadable) }
        let localState: [UInt8]
        let mode: mode_t
        switch UserFile.read(path, maxBytes: BrowserPrefs.maxLocalStateBytes) {
        case .missing: return BrowserPrefsResponse(outcome: .noFile)
        case .unreadable: return BrowserPrefsResponse(outcome: .unreadable)
        case .read(let bytes, let found): (localState, mode) = (bytes, found)
        }
        switch request.action {
        case .readChromeCountry:
            guard let values = BrowserPrefs.chromeCountry(localState: localState) else { return BrowserPrefsResponse(outcome: .unreadable) }
            return BrowserPrefsResponse(outcome: .done, values: values)
        case .removeChromeCountry:
            guard let edit = BrowserPrefs.removingChromeCountry(localState: localState) else { return BrowserPrefsResponse(outcome: .unreadable) }
            // None of the keys there: nothing to write.
            guard !edit.removed.isEmpty else { return BrowserPrefsResponse(outcome: .done) }
            guard UserFile.replace(path, with: edit.edited, mode: mode) else { return BrowserPrefsResponse(outcome: .notWritten) }
            return BrowserPrefsResponse(outcome: .done, values: edit.removed)
        case .restoreChromeCountry:
            guard let edit = BrowserPrefs.restoringChromeCountry(request.values, localState: localState) else {
                return BrowserPrefsResponse(outcome: .unreadable)
            }
            // Every key is there again (Chrome's now): nothing to write.
            guard !edit.restored.isEmpty else { return BrowserPrefsResponse(outcome: .done) }
            guard UserFile.replace(path, with: edit.edited, mode: mode) else { return BrowserPrefsResponse(outcome: .notWritten) }
            return BrowserPrefsResponse(outcome: .done, restored: edit.restored)
        }
    }

    /// Whether Chrome runs as this user: the executable paths of this user's processes
    /// (`BrowserPrefs.chromeRunning`; a path that cannot be read counts as Chrome, unless the
    /// process is gone by now). A process table that cannot be read counts as Chrome running.
    static func chromeRuns() -> Bool {
        guard let table = AgentProcesses.table()?.table else { return true }
        let own = getuid()
        let me = getpid()
        let paths: [String?] = table.filter { $0.uid == own && $0.pid != me }.compactMap { entry -> String?? in
            if entry.executablePath == nil && ProcProbe.isGone(pid: entry.pid) { return .none }
            return .some(entry.executablePath)
        }
        return BrowserPrefs.chromeRunning(processPaths: paths)
    }
}
