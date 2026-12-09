import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// launchd's job for the agent, as 0.4.2 reads it and puts it back.
//
// 0.4.1 read the job's file from this process's home directory before it asked launchd anything,
// and took a file it did not find there for a job that is missing: it asked to put back a job
// that launchd had (and that System Settings showed allowed). From 0.4.2 launchd is asked first
// (`launchctl print`, read leniently: its output is no interface), the file is looked for where
// launchd says it is, then in the passwd home, then in this process's home, and a job counts as
// missing only when launchd does not have it and no file was found (`LaunchPolicy.jobStanding`).
// A job that is missing is put back with one click (`AgentJobRestore`): the file exactly as the
// installer writes it (`AgentJobFile.render`, held against the installer by a shared fixture),
// written atomically into the user's own LaunchAgents folder, and loaded.

/// What `launchctl print gui/<uid>/dev.lumen.agent` says of the job: its file, its state and its
/// process. Only the job's own lines count (one level into the outer block, not what a block in it
/// holds), and of each the first; anything that does not read plainly is `nil`, never a guess.
public struct LaunchdJobPrint: Equatable, Sendable {
    /// The file launchd loaded the job from ("path = …"), by its full path.
    public var path: String?
    /// The job's state ("state = running", "not running", "spawn scheduled", …).
    public var state: String?
    /// The job's process ("pid = …"), when it runs.
    public var pid: Int32?

    public init(path: String? = nil, state: String? = nil, pid: Int32? = nil) {
        self.path = path
        self.state = state
        self.pid = pid
    }

    /// The job's process runs.
    public var running: Bool { state == "running" }

    public static func parse(_ text: String) -> LaunchdJobPrint {
        var found = LaunchdJobPrint()
        var seen: Set<String> = []
        var depth = 0
        for raw in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("}") {
                depth -= 1
                continue
            }
            let opens = line.hasSuffix("{")
            defer { if opens { depth += 1 } }
            guard depth == 1, !opens, let separator = line.range(of: " = ") else { continue }
            let key = String(line[..<separator.lowerBound])
            let value = String(line[separator.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard ["path", "state", "pid"].contains(key), !seen.contains(key) else { continue }
            seen.insert(key)
            guard !value.isEmpty, !value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { continue }
            switch key {
            case "path": if value.hasPrefix("/") { found.path = value }
            case "state": found.state = value
            default:
                if value.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }), value.count <= 10,
                   let number = Int64(value), number > 0, number <= Int64(Int32.max) {
                    found.pid = Int32(number)
                }
            }
        }
        return found
    }
}

/// Where the job's file was looked for.
public enum AgentJobFileSource: String, Equatable, Sendable, CaseIterable {
    /// The file launchd says it loaded the job from (`LaunchdJobPrint.path`).
    case launchd
    /// The LaunchAgents folder of the home the passwd database gives this user (`getpwuid`).
    case passwdHome
    /// The LaunchAgents folder of this process's home (`NSHomeDirectory()`), where 0.4.1 looked only.
    case processHome
}

/// What reading a file gave.
public enum AgentJobFileRead: Equatable, Sendable {
    case contents(Data)
    case failed(errno: Int32)
}

/// One place the job's file was looked for, and what it held.
public struct AgentJobFileLook: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        /// The agent's job (`AgentJobFile`); whether its program is there to run.
        case agentsJob(programExecutable: Bool)
        /// A file, and not the agent's job.
        case notTheAgents
        /// No file could be read there, for this reason.
        case unreadable(errno: Int32)
    }

    public var source: AgentJobFileSource
    public var path: String
    public var outcome: Outcome

    public init(source: AgentJobFileSource, path: String, outcome: Outcome) {
        self.source = source
        self.path = path
        self.outcome = outcome
    }
}

/// Where the job's file was looked for, and which one is taken: the first whose program is there,
/// else the first that is the agent's job; none when no place holds the agent's job.
public struct AgentJobFileSearch: Equatable, Sendable {
    public var file: AgentJobFile?
    public var source: AgentJobFileSource?
    public var path: String?
    public var looks: [AgentJobFileLook]

    public init(file: AgentJobFile?, source: AgentJobFileSource?, path: String?, looks: [AgentJobFileLook]) {
        self.file = file
        self.source = source
        self.path = path
        self.looks = looks
    }

    /// For the log: each place by its label and what it gave, errno included. No path: a path
    /// holds the user's name.
    public var summary: String {
        guard !looks.isEmpty else { return "no place to look" }
        return looks.map { look in
            let said: String
            switch look.outcome {
            case .agentsJob(true): said = "the agent's job"
            case .agentsJob(false): said = "the agent's job, its program is not there"
            case .notTheAgents: said = "not the agent's job"
            case .unreadable(let code): said = "errno \(code)"
            }
            return "\(look.source.rawValue): \(said)"
        }.joined(separator: "; ")
    }
}

extension LaunchPolicy {
    /// The places the job's file is looked for, in this order: the file launchd names (only when
    /// it is a file of the agent's job by its name), the passwd home's, this process's home's. The
    /// same file is looked at once, under the first of its names; a home that is not a full path
    /// does not count.
    public static func jobFileCandidates(launchdPath: String?, passwdHome: String?,
                                         processHome: String?) -> [(source: AgentJobFileSource, path: String)] {
        let fileName = "\(HelperNames.agentLabel).plist"
        var found: [(source: AgentJobFileSource, path: String)] = []
        func add(_ source: AgentJobFileSource, _ path: String) {
            guard !found.contains(where: { $0.path == path }) else { return }
            found.append((source, path))
        }
        if let path = launchdPath, path.hasPrefix("/"), path.split(separator: "/").last.map(String.init) == fileName {
            add(.launchd, path)
        }
        for (source, home) in [(AgentJobFileSource.passwdHome, passwdHome), (.processHome, processHome)] {
            guard var home = home, home.hasPrefix("/") else { continue }
            while home.count > 1, home.hasSuffix("/") { home.removeLast() }
            add(source, jobFilePath(homeDirectory: home == "/" ? "" : home))
        }
        return found
    }

    /// Reads each place in turn (`AgentJobFileSearch`).
    public static func lookForJobFile(_ candidates: [(source: AgentJobFileSource, path: String)], read: (String) -> AgentJobFileRead,
                                      isExecutable: (String) -> Bool) -> AgentJobFileSearch {
        var looks: [AgentJobFileLook] = []
        var files: [(file: AgentJobFile, source: AgentJobFileSource, path: String, runs: Bool)] = []
        for (source, path) in candidates {
            switch read(path) {
            case .failed(let code):
                looks.append(AgentJobFileLook(source: source, path: path, outcome: .unreadable(errno: code)))
            case .contents(let data):
                guard let file = AgentJobFile(plist: data) else {
                    looks.append(AgentJobFileLook(source: source, path: path, outcome: .notTheAgents))
                    continue
                }
                let runs = isExecutable(file.program)
                looks.append(AgentJobFileLook(source: source, path: path, outcome: .agentsJob(programExecutable: runs)))
                files.append((file, source, path, runs))
            }
        }
        guard let chosen = files.first(where: { $0.runs }) ?? files.first else {
            return AgentJobFileSearch(file: nil, source: nil, path: nil, looks: looks)
        }
        return AgentJobFileSearch(file: chosen.file, source: chosen.source, path: chosen.path, looks: looks)
    }
}

extension AgentJob {
    /// launchd's job as the macOS layer reads it (0.4.2): launchd first (`launchctl print` of the
    /// job; status 0 when it has it), its switch (`launchctl print-disabled` of the domain), then
    /// the file where launchd says it is, in the passwd home, and in this process's home.
    public static func read(printed: (status: Int32, output: String), disabledListing: (status: Int32, output: String),
                            passwdHome: String?, processHome: String?, readFile: (String) -> AgentJobFileRead,
                            isExecutable: (String) -> Bool) -> AgentJob {
        let loaded = printed.status == 0
        let print = loaded ? LaunchdJobPrint.parse(printed.output) : nil
        let switchedOff = disabledListing.status == 0
            ? LaunchPolicy.isSwitchedOff(listing: disabledListing.output, label: HelperNames.agentLabel) : nil
        let candidates = LaunchPolicy.jobFileCandidates(launchdPath: print?.path, passwdHome: passwdHome, processHome: processHome)
        let search = LaunchPolicy.lookForJobFile(candidates, read: readFile, isExecutable: isExecutable)
        return AgentJob(file: search.file, loaded: loaded, switchedOff: switchedOff,
                        running: loaded && LaunchPolicy.isRunning(printed: printed.output), printed: print, fileSearch: search)
    }
}

extension AgentJobFile {
    /// The job's file exactly as scripts/install.sh.in writes it (the same keys, in the same order,
    /// with the same tabs; ZC_HOME only when given, without trailing slashes), for `program` and
    /// the state directory `zcHome`. `nil` for what would not make a valid property list or a job
    /// that runs, as the installer refuses it: a value that is no full path, or holds &, <, > or a
    /// control character. Held against the installer's own output by a fixture
    /// (Tests/ZCCoreTests/Fixtures/agent-job*.plist, read by ci/tests/test_scripts.py too).
    public static func render(program: String, zcHome: String?) -> Data? {
        func plain(_ value: String) -> Bool {
            value.hasPrefix("/") && !value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f || "&<>".unicodeScalars.contains($0) }
        }
        guard plain(program) else { return nil }
        var homeEntry: String?
        if var home = zcHome {
            while home.hasSuffix("/") { home.removeLast() }
            guard plain(home) else { return nil }
            homeEntry = "\t\t<key>ZC_HOME</key><string>\(home)</string>"
        }
        var lines = [
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<plist version=\"1.0\">", "<dict>",
            "\t<key>Label</key>", "\t<string>\(HelperNames.agentLabel)</string>",
            "\t<key>ProgramArguments</key>", "\t<array>", "\t\t<string>\(program)</string>", "\t</array>",
            "\t<key>EnvironmentVariables</key>", "\t<dict>", "\t\t<key>ZC_STARTED_BY</key><string>launchd</string>",
        ]
        if let entry = homeEntry { lines.append(entry) }
        lines += [
            "\t</dict>",
            "\t<key>RunAtLoad</key>", "\t<true/>", "\t<key>KeepAlive</key>", "\t<true/>",
            "\t<key>LimitLoadToSessionType</key>", "\t<string>Aqua</string>",
            "\t<key>ProcessType</key>", "\t<string>Interactive</string>",
            "</dict>", "</plist>",
        ]
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }
}

/// Reads a job file: a plain file (a link to one is followed, as launchd follows it), at most
/// `limit` bytes, opened without blocking; why not otherwise, by errno.
public enum AgentJobFileReader {
    public static let limit = 64 * 1024

    public static func read(_ path: String) -> AgentJobFileRead {
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return .failed(errno: errno) }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return .failed(errno: errno) }
        switch info.st_mode & S_IFMT {
        case S_IFREG: break
        case S_IFDIR: return .failed(errno: EISDIR)
        default: return .failed(errno: EINVAL)
        }
        guard Int(info.st_size) <= limit else { return .failed(errno: EFBIG) }
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { Glue.read(descriptor, $0.baseAddress, $0.count) }
            if count < 0 { return .failed(errno: errno) }
            if count == 0 { break }
            data.append(contentsOf: chunk[0..<count])
            if data.count > limit { return .failed(errno: EFBIG) }
        }
        return .contents(data)
    }
}

/// Writes the job's file into `<home>/Library/LaunchAgents` as the user, atomically: a temporary
/// file in the same folder (created anew, never through a link, mode 0644 whatever the umask),
/// then renamed over the file's name. The folder is made (0755) when it is not there; a folder or
/// a file that is a link, or is not the user's, is left alone. Everything after the first look is
/// done relative to the folder as opened, so that nothing swapped in between is followed.
public enum AgentJobFileWriter {
    public enum Failure: Error, Equatable, Sendable {
        /// The home given is no full path.
        case noHome
        /// The LaunchAgents folder or the file is a link.
        case linkInTheWay
        /// Something that is not a folder stands where the LaunchAgents folder goes.
        case notAFolder
        /// Something that is not a file stands under the file's name.
        case notAFile
        /// The folder or the file is not the user's.
        case notTheUsers
        case cannotWrite(errno: Int32)

        /// For the log: a label, and the errno where there is one.
        public var label: String {
            switch self {
            case .noHome: return "noHome"
            case .linkInTheWay: return "linkInTheWay"
            case .notAFolder: return "notAFolder"
            case .notAFile: return "notAFile"
            case .notTheUsers: return "notTheUsers"
            case .cannotWrite(let code): return "errno \(code)"
            }
        }
    }

    public typealias Result = Swift.Result<String, Failure>

    public static func write(_ contents: Data, homeDirectory: String, uid: UInt32) -> Result {
        var home = homeDirectory
        guard home.hasPrefix("/") else { return .failure(.noHome) }
        while home.count > 1, home.hasSuffix("/") { home.removeLast() }
        let folder = (home == "/" ? "" : home) + "/Library/LaunchAgents"
        let name = "\(HelperNames.agentLabel).plist"
        var info = stat()
        var made = false
        if lstat(folder, &info) != 0 {
            guard errno == ENOENT else { return .failure(.cannotWrite(errno: errno)) }
            guard mkdir(folder, 0o755) == 0 else { return .failure(.cannotWrite(errno: errno)) }
            made = true
        } else {
            switch info.st_mode & S_IFMT {
            case S_IFLNK: return .failure(.linkInTheWay)
            case S_IFDIR: break
            default: return .failure(.notAFolder)
            }
        }
        let directory = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else {
            switch errno {
            case ELOOP: return .failure(.linkInTheWay)
            case ENOTDIR: return .failure(.notAFolder)
            default: return .failure(.cannotWrite(errno: errno))
            }
        }
        defer { close(directory) }
        guard fstat(directory, &info) == 0 else { return .failure(.cannotWrite(errno: errno)) }
        guard info.st_mode & S_IFMT == S_IFDIR else { return .failure(.notAFolder) }
        guard info.st_uid == uid else { return .failure(.notTheUsers) }
        // As the installer's mkdir -p makes it, whatever the umask: a folder that was there keeps its mode.
        if made, fchmod(directory, 0o755) != 0 { return .failure(.cannotWrite(errno: errno)) }
        if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            switch info.st_mode & S_IFMT {
            case S_IFLNK: return .failure(.linkInTheWay)
            case S_IFREG: break
            default: return .failure(.notAFile)
            }
            guard info.st_uid == uid else { return .failure(.notTheUsers) }
        } else if errno != ENOENT {
            return .failure(.cannotWrite(errno: errno))
        }
        // The installer's own temporary name; a leftover of a run that died goes first (unlinkat
        // removes a link itself, never what it points to).
        let temporary = ".\(name).new-\(getpid())"
        _ = unlinkat(directory, temporary, 0)
        let file = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard file >= 0 else { return .failure(.cannotWrite(errno: errno)) }
        var failure: Int32 = fchmod(file, 0o644) == 0 ? 0 : errno
        if failure == 0 {
            contents.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                var offset = 0
                while offset < buffer.count {
                    let written = Glue.write(file, buffer.baseAddress! + offset, buffer.count - offset)
                    if written <= 0 {
                        failure = written < 0 ? errno : EIO
                        return
                    }
                    offset += written
                }
            }
        }
        if failure == 0, fsync(file) != 0 { failure = errno }
        close(file)
        if failure == 0, renameat(directory, temporary, directory, name) != 0 { failure = errno }
        guard failure == 0 else {
            _ = unlinkat(directory, temporary, 0)
            return .failure(.cannotWrite(errno: failure))
        }
        return .success(folder + "/" + name)
    }
}

/// The plain C calls under names the methods of this file do not hide.
private enum Glue {
    static func read(_ descriptor: Int32, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int {
        #if canImport(Glibc)
        return Glibc.read(descriptor, buffer, count)
        #else
        return Darwin.read(descriptor, buffer, count)
        #endif
    }

    static func write(_ descriptor: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int {
        #if canImport(Glibc)
        return Glibc.write(descriptor, buffer, count)
        #else
        return Darwin.write(descriptor, buffer, count)
        #endif
    }
}

/// Putting launchd's job for the agent back with one click ("Restore Background Job", 0.4.2):
/// when it may be done, what is written, and what came of it. Only on the user's click
/// (`WindowEffect.restoreAgentJob`); nothing here runs by itself.
public enum AgentJobRestore {
    /// The one copy that puts the job back: the installed one, which the job runs.
    public static let installedBundle = "/Applications/ZoneCloak.app"
    /// The program the job runs, as the installer names it.
    public static let program = installedBundle + "/Contents/MacOS/zonecloak"

    public enum Refusal: String, Equatable, Sendable {
        /// This copy does not run from /Applications/ZoneCloak.app (opened from a download, a
        /// copy elsewhere): the job it wrote would run another program than the one installed.
        case notTheInstalledCopy
        /// The system helper is not installed: the job is the installer's, and so is the helper.
        case helperNotInstalled
        /// The job is not missing as this process last measured it (launchd has it, or a file of
        /// it was found), or this process is launchd's agent: nothing is rewritten.
        case jobNotMissing
        /// The file could not be made for this state directory (`AgentJobFile.render`).
        case cannotRender
    }

    /// Why the job may not be put back now; `nil` when it may.
    public static func refusal(bundlePath: String, helperInstalled: Bool, standing: LaunchPolicy.JobStanding,
                               startedByLaunchd: Bool) -> Refusal? {
        var bundle = bundlePath
        while bundle.count > 1, bundle.hasSuffix("/") { bundle.removeLast() }
        guard bundle == installedBundle else { return .notTheInstalledCopy }
        guard helperInstalled else { return .helperNotInstalled }
        guard !startedByLaunchd, standing == .noJobFile else { return .jobNotMissing }
        return nil
    }

    /// The state directory the job hands its agent (ZC_HOME): none when this process's is the
    /// usual one of the passwd home, which the job's agent uses without being told; this
    /// process's, named, otherwise, so that the job's agent uses the same.
    public static func zcHome(stateHome: URL, passwdHome: String?) -> String? {
        if let home = passwdHome, home.hasPrefix("/"),
           LaunchPolicy.samePath(stateHome, Store.defaultHome(environment: [:], homeDirectory: home)) {
            return nil
        }
        var path = stateHome.standardizedFileURL.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    public enum Outcome: Equatable, Sendable {
        case refused(Refusal)
        case notWritten(AgentJobFileWriter.Failure)
        /// The file is back. `loaded`: launchd took it (true) or refused (false); `nil` when it was
        /// not asked, the job's switch not reading plainly as on (the user's switch is never
        /// overruled, nor guessed: `LaunchPolicy.jobStartsTheAgent`).
        case written(loaded: Bool?)

        /// For the log: labels and errno only, no path.
        public var logText: String {
            switch self {
            case .refused(let why): return "refused: \(why.rawValue)"
            case .notWritten(let failure): return "not written: \(failure.label)"
            case .written(true?): return "written, loaded"
            case .written(false?): return "written, launchd did not load it"
            case .written(nil): return "written, not loaded: the switch does not read as on"
            }
        }
    }

    /// Writes the file (`write`, into the passwd home) and has launchd load it (`bootstrap`, by
    /// the path written) when the job's switch reads plainly as on.
    public static func perform(refusal: Refusal?, contents: Data?, switchedOff: Bool?, write: (Data) -> AgentJobFileWriter.Result,
                               bootstrap: (String) -> Bool) -> Outcome {
        if let refusal = refusal { return .refused(refusal) }
        guard let contents = contents else { return .refused(.cannotRender) }
        switch write(contents) {
        case .failure(let failure): return .notWritten(failure)
        case .success(let path):
            guard switchedOff == false else { return .written(loaded: nil) }
            return .written(loaded: bootstrap(path))
        }
    }
}

extension WindowModel {
    /// What the window is answered when the job was put back (`WindowEffect.restoreAgentJob`):
    /// done once the file is back, whatever launchd said (what the job's switch says, the
    /// Overview says next); refused otherwise.
    public static func restoreAnswer(_ outcome: AgentJobRestore.Outcome) -> WindowAnswer {
        if case .written = outcome { return .done }
        return .refused
    }
}
