import XCTest
@testable import ZCCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// 0.4.2: launchd is asked about the agent's job before its file is, the file is looked for where
/// launchd and the passwd database say it is, and a job that is really missing is put back with
/// one click (`AgentJobRestore`), byte for byte as the installer writes it.
final class AgentJobRestoreTests: XCTestCase {
    private let program = "/Applications/ZoneCloak.app/Contents/MacOS/zonecloak"
    private let home = "/Users/someone"
    private var jobPath: String { home + "/Library/LaunchAgents/dev.lumen.agent.plist" }

    // MARK: What `launchctl print` says

    /// As macOS 15 prints a job of the GUI domain that runs (shortened; the order and the nesting as printed).
    static let printedRunning = """
    gui/501/dev.lumen.agent = {
    \tactive count = 1
    \tpath = /Users/someone/Library/LaunchAgents/dev.lumen.agent.plist
    \ttype = LaunchAgent
    \tstate = running

    \tprogram = /Applications/ZoneCloak.app/Contents/MacOS/zonecloak
    \targuments = {
    \t\t/Applications/ZoneCloak.app/Contents/MacOS/zonecloak
    \t}

    \tinherited environment = {
    \t\tSSH_AUTH_SOCK => /private/tmp/com.apple.launchd.abc/Listeners
    \t}

    \tenvironment = {
    \t\tZC_STARTED_BY => launchd
    \t\tXPC_SERVICE_NAME => dev.lumen.agent
    \t}

    \tdomain = gui/501 [100005]
    \tasid = 100005
    \tminimum runtime = 10
    \texit timeout = 5
    \truns = 3
    \tpid = 4242
    \timmediate reason = speculative
    \tforks = 0
    \texecs = 1
    \tlast exit code = 0

    \tendpoints = {
    \t\t"dev.lumen.agent.port" = {
    \t\t\tport = 0x1a03
    \t\t\tactive = 0
    \t\t\tstate = active
    \t\t\tpid = 77
    \t\t}
    \t}

    \tproperties = keepalive | runatload | inferred program
    }
    """

    /// The same job between two runs: no pid, and the job's own state says so.
    static let printedWaiting = """
    gui/501/dev.lumen.agent = {
    \tactive count = 0
    \tpath = /Users/someone/Library/LaunchAgents/dev.lumen.agent.plist
    \ttype = LaunchAgent
    \tstate = spawn scheduled

    \tprogram = /Applications/ZoneCloak.app/Contents/MacOS/zonecloak
    \tspawn type = interactive (4)
    \tlast exit code = 0
    }
    """

    func testTheJobsPathStateAndPidAreReadFromWhatLaunchctlPrints() {
        let running = LaunchdJobPrint.parse(Self.printedRunning)
        XCTAssertEqual(running.path, jobPath)
        XCTAssertEqual(running.state, "running")
        XCTAssertEqual(running.pid, 4242, "the job's own pid, not that of an endpoint further in")
        XCTAssertTrue(running.running)
        let waiting = LaunchdJobPrint.parse(Self.printedWaiting)
        XCTAssertEqual(waiting.path, jobPath)
        XCTAssertEqual(waiting.state, "spawn scheduled")
        XCTAssertNil(waiting.pid)
        XCTAssertFalse(waiting.running)
    }

    func testWhatLaunchctlPrintsIsNoInterfaceAnythingElseReadsAsNotKnown() {
        // Not an API: whatever does not read plainly is nil, never a guess.
        for garbage in ["", "Could not find service \"dev.lumen.agent\" in domain for user gui: 501",
                        "\u{0}\u{1}\u{2}", "{{{{", "}}}}", "= = =", "path =", "pid =", "state ="] {
            XCTAssertEqual(LaunchdJobPrint.parse(garbage), LaunchdJobPrint(), garbage.debugDescription)
        }
        let odd = """
        gui/501/dev.lumen.agent = {
        \tpath = Library/LaunchAgents/dev.lumen.agent.plist
        \tpid = 12abc
        \tstate =
        }
        """
        XCTAssertEqual(LaunchdJobPrint.parse(odd), LaunchdJobPrint(), "a relative path, a pid that is no number, an empty state")
        for pid in ["0", "-5", "99999999999", "+7", " "] {
            XCTAssertNil(LaunchdJobPrint.parse("x = {\n\tpid = \(pid)\n}").pid, pid)
        }
        // Only the job's own lines count: what a block inside it holds is not the job's.
        let nested = """
        gui/501/dev.lumen.agent = {
        \tendpoints = {
        \t\tpath = /tmp/elsewhere.plist
        \t\tpid = 77
        \t\tstate = running
        \t}
        }
        """
        XCTAssertEqual(LaunchdJobPrint.parse(nested), LaunchdJobPrint())
        // The first of each line is the job's; a later one does not overrule it.
        let twice = "x = {\n\tstate = waiting\n\tstate = running\n\tpid = 5\n\tpid = 6\n}"
        XCTAssertEqual(LaunchdJobPrint.parse(twice), LaunchdJobPrint(path: nil, state: "waiting", pid: 5))
        // A very long text is read without trouble.
        let long = String(repeating: "\tnoise = {\n\t\tpid = 1\n\t}\n", count: 5_000)
        XCTAssertEqual(LaunchdJobPrint.parse("x = {\n" + long + "\tpid = 9\n}").pid, 9)
    }

    // MARK: Where the file is looked for

    func testTheFileIsLookedForWhereLaunchdSaysThenInThePasswdHomeThenInThisProcesssHome() {
        let candidates = LaunchPolicy.jobFileCandidates(launchdPath: "/Volumes/Other/someone/Library/LaunchAgents/dev.lumen.agent.plist",
                                                        passwdHome: home, processHome: "/private/var/sandbox/home")
        XCTAssertEqual(candidates.map(\.source), [.launchd, .passwdHome, .processHome])
        XCTAssertEqual(candidates.map(\.path), ["/Volumes/Other/someone/Library/LaunchAgents/dev.lumen.agent.plist", jobPath,
                                                "/private/var/sandbox/home/Library/LaunchAgents/dev.lumen.agent.plist"])
        // The same file is looked at once, under the first name for it.
        let same = LaunchPolicy.jobFileCandidates(launchdPath: jobPath, passwdHome: home + "/", processHome: home)
        XCTAssertEqual(same.map(\.source), [.launchd])
        // launchd's path counts only when it names the agent's job file; a home that is not absolute does not count.
        for other in ["/tmp/evil.plist", "/Users/someone/Library/LaunchAgents/dev.lumen.agent.plist.bak", "relative/dev.lumen.agent.plist",
                      "/Users/someone/Library/LaunchAgents/xdev.lumen.agent.plist"] {
            XCTAssertEqual(LaunchPolicy.jobFileCandidates(launchdPath: other, passwdHome: nil, processHome: "").map(\.source), [], other)
        }
        XCTAssertEqual(LaunchPolicy.jobFileCandidates(launchdPath: nil, passwdHome: nil, processHome: home).map(\.source), [.processHome])
    }

    private func jobText(program: String = "/Applications/ZoneCloak.app/Contents/MacOS/zonecloak", label: String = "dev.lumen.agent") -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Label</key><string>\(label)</string>
        <key>ProgramArguments</key><array><string>\(program)</string></array></dict></plist>
        """.utf8)
    }

    func testAFileOnlyInThePasswdHomeIsTheJobsFile() {
        // The case of 0.4.1's false advice: the process's home is not where the installer wrote.
        let candidates = LaunchPolicy.jobFileCandidates(launchdPath: nil, passwdHome: home, processHome: "/elsewhere")
        let found = LaunchPolicy.lookForJobFile(candidates, read: { path in
            path == self.jobPath ? .contents(self.jobText()) : .failed(errno: ENOENT)
        }, isExecutable: { $0 == self.program })
        XCTAssertEqual(found.file, AgentJobFile(program: program))
        XCTAssertEqual(found.source, .passwdHome)
        XCTAssertEqual(found.path, jobPath)
        XCTAssertEqual(found.looks.map(\.outcome), [.agentsJob(programExecutable: true), .unreadable(errno: ENOENT)])
        XCTAssertEqual(found.summary, "passwdHome: the agent's job; processHome: errno \(ENOENT)")
        XCTAssertFalse(found.summary.contains("/"), "labels and numbers only, no paths")
    }

    func testAFileWhoseProgramRunsIsPreferredToOneWhoseProgramIsGone() {
        let candidates = LaunchPolicy.jobFileCandidates(launchdPath: "/old/Library/LaunchAgents/dev.lumen.agent.plist", passwdHome: home,
                                                        processHome: home)
        let found = LaunchPolicy.lookForJobFile(candidates, read: { path in
            path == self.jobPath ? .contents(self.jobText()) : .contents(self.jobText(program: "/Users/someone/Applications/ZoneCloak.app/x"))
        }, isExecutable: { $0 == self.program })
        XCTAssertEqual(found.source, .passwdHome)
        XCTAssertEqual(found.file?.program, program)
        // Only programs that are gone: the first of them, which says the program is gone.
        let gone = LaunchPolicy.lookForJobFile(candidates, read: { _ in .contents(self.jobText()) }, isExecutable: { _ in false })
        XCTAssertEqual(gone.source, .launchd)
        XCTAssertEqual(gone.file?.program, program)
        XCTAssertFalse(LaunchPolicy.JobReading(AgentJob(file: gone.file, loaded: false, switchedOff: false),
                                               stateHome: URL(fileURLWithPath: home + "/Library/Application Support/ZoneCloak"),
                                               homeDirectory: home, isExecutable: { _ in false }).programExecutable)
    }

    func testNoFileAnywhereIsNoneWithEachErrno() {
        let candidates = LaunchPolicy.jobFileCandidates(launchdPath: nil, passwdHome: home, processHome: "/other")
        let found = LaunchPolicy.lookForJobFile(candidates, read: { path in
            path == self.jobPath ? .contents(self.jobText(label: "com.example.other")) : .failed(errno: EACCES)
        }, isExecutable: { _ in true })
        XCTAssertNil(found.file)
        XCTAssertNil(found.source)
        XCTAssertNil(found.path)
        XCTAssertEqual(found.looks.map(\.outcome), [.notTheAgents, .unreadable(errno: EACCES)])
        XCTAssertEqual(found.summary, "passwdHome: not the agent's job; processHome: errno \(EACCES)")
        XCTAssertEqual(LaunchPolicy.lookForJobFile([], read: { _ in .failed(errno: 0) }, isExecutable: { _ in true }).summary, "no place to look")
    }

    // MARK: The whole reading: launchd first

    private func read(printed: (Int32, String), listing: (Int32, String) = (0, "\t\"dev.lumen.agent\" => enabled\n"),
                      files: [String: Data] = [:], executable: Bool = true) -> AgentJob {
        AgentJob.read(printed: printed, disabledListing: listing, passwdHome: home, processHome: home,
                      readFile: { files[$0].map { .contents($0) } ?? .failed(errno: ENOENT) }, isExecutable: { _ in executable })
    }

    func testLaunchdIsAskedFirstAndItsPathIsReadEvenWhenTheUsualPlaceIsEmpty() {
        let moved = "/Volumes/Data/someone/Library/LaunchAgents/dev.lumen.agent.plist"
        let printed = Self.printedRunning.replacingOccurrences(of: jobPath, with: moved)
        let job = read(printed: (0, printed), files: [moved: jobText()])
        XCTAssertTrue(job.loaded)
        XCTAssertTrue(job.running)
        XCTAssertEqual(job.switchedOff, false)
        XCTAssertEqual(job.file, AgentJobFile(program: program))
        XCTAssertEqual(job.fileSearch?.source, .launchd)
        XCTAssertEqual(job.fileSearch?.path, moved)
        XCTAssertEqual(job.printed?.pid, 4242)
    }

    func testAJobLaunchdDoesNotHaveIsReadFromTheFilesAlone() {
        let job = read(printed: (113, "Could not find service \"dev.lumen.agent\" in domain for user gui: 501"), files: [jobPath: jobText()])
        XCTAssertFalse(job.loaded)
        XCTAssertFalse(job.running)
        XCTAssertNil(job.printed)
        XCTAssertEqual(job.fileSearch?.source, .passwdHome)
        XCTAssertEqual(job.file?.program, program)
        let none = read(printed: (113, ""), listing: (1, ""))
        XCTAssertNil(none.file)
        XCTAssertNil(none.switchedOff, "a listing that could not be read is neither on nor off")
        XCTAssertEqual(none.fileSearch?.looks.map(\.outcome), [.unreadable(errno: ENOENT)])
    }

    func testALoadedJobWhoseFileCannotBeReadIsNotJudgedByAnotherFile() {
        // Review fix: launchd runs what it loaded. Its file moved away and unread, a runnable file in
        // the passwd home says nothing of the job launchd has.
        let moved = "/Volumes/Data/someone/Library/LaunchAgents/dev.lumen.agent.plist"
        let printed = Self.printedRunning.replacingOccurrences(of: jobPath, with: moved)
        let job = read(printed: (0, printed), files: [jobPath: jobText()])
        XCTAssertTrue(job.loaded)
        XCTAssertNil(job.file)
        XCTAssertEqual(job.fileSearch?.looks.map(\.source), [.launchd, .passwdHome], "every place is still looked at, for the log")
        XCTAssertEqual(standing(job), .unknown)
        XCTAssertFalse(LaunchPolicy.jobRunsTheAgent(job, stateHome: usualState, homeDirectory: home, isExecutable: { _ in true }))
        // launchd has the job and names no file of it: the homes' files, the runnable one first, as before.
        let noPath = read(printed: (0, "gui/501/dev.lumen.agent = {\n\tstate = running\n}"), files: [jobPath: jobText()])
        XCTAssertEqual(noPath.file?.program, program)
        XCTAssertEqual(noPath.fileSearch?.source, .passwdHome)
    }

    // MARK: Where the job stands (the rule of 0.4.2)

    private let usualState = URL(fileURLWithPath: "/Users/someone/Library/Application Support/ZoneCloak", isDirectory: true)

    private func standing(_ job: AgentJob, executable: Bool = true) -> LaunchPolicy.JobStanding {
        LaunchPolicy.jobStanding(startedByLaunchd: false,
                                 reading: LaunchPolicy.JobReading(job, stateHome: usualState, homeDirectory: home, isExecutable: { _ in executable }),
                                 waitsForItself: false, mayHandOver: true, refused: false)
    }

    func testAJobLaunchdHasIsNeverMissingWhateverItsFile() {
        // launchd has the job; its file could not be found or read: nothing is said of it, and
        // nothing is put back (0.4.1 said "put it back" here).
        let loaded = read(printed: (0, Self.printedRunning))
        XCTAssertNil(loaded.file)
        XCTAssertNotEqual(standing(loaded), .noJobFile)
        XCTAssertEqual(standing(loaded), .unknown)
        // launchd has it and its file is read where launchd says: the hand-over as before.
        let readable = read(printed: (0, Self.printedRunning), files: [jobPath: jobText()])
        XCTAssertEqual(standing(readable), .handingOver)
        // launchd has it and its program is gone: launchd's matter, not a missing job.
        XCTAssertNotEqual(standing(readable, executable: false), .noJobFile)
    }

    func testAJobLaunchdDoesNotHaveAndNoFileIsMissing() {
        XCTAssertEqual(standing(read(printed: (113, ""))), .noJobFile)
        XCTAssertEqual(standing(read(printed: (113, ""), listing: (0, "\"dev.lumen.agent\" => disabled"))), .noJobFile,
                       "the file first: switching on would not help")
        // The file only in the passwd home: there, and the job can run the agent.
        let passwdOnly = AgentJob.read(printed: (113, ""), disabledListing: (0, ""), passwdHome: home, processHome: "/elsewhere",
                                       readFile: { $0 == self.jobPath ? .contents(self.jobText()) : .failed(errno: ENOENT) },
                                       isExecutable: { _ in true })
        XCTAssertEqual(standing(passwdOnly), .handingOver)
        // A file whose program is gone, and launchd does not have the job: missing.
        XCTAssertEqual(standing(read(printed: (113, ""), files: [jobPath: jobText()]), executable: false), .noJobFile)
    }

    // MARK: The file as the installer writes it

    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    func testTheRenderedFileIsTheInstallersByteForByte() throws {
        // The same fixtures are held against what scripts/install.sh.in writes (ci/tests/test_scripts.py).
        let usual = try Data(contentsOf: Self.fixtures.appendingPathComponent("agent-job.plist"))
        XCTAssertEqual(AgentJobFile.render(program: program, zcHome: nil), usual)
        let withHome = try Data(contentsOf: Self.fixtures.appendingPathComponent("agent-job-zc-home.plist"))
        XCTAssertEqual(AgentJobFile.render(program: program, zcHome: "/opt/zc state"), withHome)
        XCTAssertEqual(AgentJobFile.render(program: program, zcHome: "/opt/zc state//"), withHome, "trailing slashes go, as the installer drops them")
        // What it says reads back as the agent's job.
        XCTAssertEqual(AgentJobFile(plist: usual), AgentJobFile(program: program, environment: ["ZC_STARTED_BY": "launchd"]))
        XCTAssertEqual(AgentJobFile(plist: withHome),
                       AgentJobFile(program: program, environment: ["ZC_STARTED_BY": "launchd", "ZC_HOME": "/opt/zc state"]))
    }

    func testWhatWouldBreakTheFileIsNotRendered() {
        // The installer refuses these too (ZC_HOME cannot hold &, < or >): no half-valid property list.
        for bad in ["/a&b", "/a<b", "/a>b", "/a\nb", "/a\u{7}b", "relative", "", "/", "//"] {
            XCTAssertNil(AgentJobFile.render(program: program, zcHome: bad), bad.debugDescription)
        }
        for bad in ["/x&y/zonecloak", "/x<y/zonecloak", "/x>y/zonecloak", "/x\ny/zonecloak", "zonecloak", ""] {
            XCTAssertNil(AgentJobFile.render(program: bad, zcHome: nil), bad.debugDescription)
        }
    }

    func testTheStateDirectoryIsHandedOnOnlyWhenItIsNotTheUsualOne() {
        XCTAssertNil(AgentJobRestore.zcHome(stateHome: usualState, passwdHome: home))
        XCTAssertNil(AgentJobRestore.zcHome(stateHome: URL(fileURLWithPath: usualState.path + "/"), passwdHome: home + "/"))
        XCTAssertEqual(AgentJobRestore.zcHome(stateHome: URL(fileURLWithPath: "/opt/zc state/", isDirectory: true), passwdHome: home),
                       "/opt/zc state")
        // This process's home is not the passwd one: its state directory is named, so that the
        // job's agent, started with the passwd home, uses the same one.
        XCTAssertEqual(AgentJobRestore.zcHome(stateHome: URL(fileURLWithPath: "/elsewhere/Library/Application Support/ZoneCloak"),
                                              passwdHome: home), "/elsewhere/Library/Application Support/ZoneCloak")
    }

    // MARK: When it may be put back

    func testItIsPutBackOnlyByTheInstalledCopyWithTheHelperInstalledWhenTheJobIsMissing() {
        func refusal(_ bundle: String = "/Applications/ZoneCloak.app", helper: Bool = true, standing: LaunchPolicy.JobStanding = .noJobFile,
                     byLaunchd: Bool = false) -> AgentJobRestore.Refusal? {
            AgentJobRestore.refusal(bundlePath: bundle, helperInstalled: helper, standing: standing, startedByLaunchd: byLaunchd)
        }
        XCTAssertNil(refusal())
        XCTAssertNil(refusal("/Applications/ZoneCloak.app/"))
        for elsewhere in ["/Users/someone/Downloads/ZoneCloak.app", "/Applications/ZoneCloak 2.app", "/Applications/Other/ZoneCloak.app",
                          "/private/var/folders/x/T/AppTranslocation/1/d/ZoneCloak.app", "/Applications/ZoneCloak.app/../ZoneCloak.app", ""] {
            XCTAssertEqual(refusal(elsewhere), .notTheInstalledCopy, elsewhere)
        }
        XCTAssertEqual(refusal(helper: false), .helperNotInstalled)
        for standing in LaunchPolicy.JobStanding.allCases where standing != .noJobFile {
            XCTAssertEqual(refusal(standing: standing), .jobNotMissing, "\(standing)")
        }
        XCTAssertEqual(refusal(byLaunchd: true), .jobNotMissing, "launchd's own agent is the job")
    }

    // MARK: Writing it

    private var top: URL!

    override func setUp() {
        super.setUp()
        top = FileManager.default.temporaryDirectory.appendingPathComponent("zc-jobfile-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: top.appendingPathComponent("Library"), withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: top)
        super.tearDown()
    }

    private var me: UInt32 { UInt32(getuid()) }
    private var agents: String { top.path + "/Library/LaunchAgents" }
    private var target: String { agents + "/dev.lumen.agent.plist" }
    private let contents = Data("<plist/>\n".utf8)

    private func mode(_ path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode & 0o7777
    }

    func testTheFileIsWrittenWithTheFolderMadeAsTheInstallerMakesIt() throws {
        let previous = umask(0o077)
        defer { umask(previous) }
        XCTAssertEqual(AgentJobFileWriter.write(contents, homeDirectory: top.path, uid: me), .success(target))
        XCTAssertEqual(FileManager.default.contents(atPath: target), contents)
        XCTAssertEqual(mode(target), 0o644, "whatever the umask")
        XCTAssertEqual(mode(agents), 0o755)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: agents), ["dev.lumen.agent.plist"], "no temporary file is left")
        // Written again over a file of the user's: replaced whole.
        XCTAssertEqual(AgentJobFileWriter.write(Data("again\n".utf8), homeDirectory: top.path + "/", uid: me), .success(target))
        XCTAssertEqual(FileManager.default.contents(atPath: target), Data("again\n".utf8))
        // A leftover temporary file of a run that died is no obstacle, and goes.
        let leftover = agents + "/.dev.lumen.agent.plist.new-\(getpid())"
        XCTAssertTrue(FileManager.default.createFile(atPath: leftover, contents: Data("x".utf8)))
        XCTAssertEqual(AgentJobFileWriter.write(contents, homeDirectory: top.path, uid: me), .success(target))
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover))
    }

    func testAnExistingFolderKeepsItsMode() throws {
        try FileManager.default.createDirectory(atPath: agents, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        XCTAssertEqual(AgentJobFileWriter.write(contents, homeDirectory: top.path, uid: me), .success(target))
        XCTAssertEqual(mode(agents), 0o700)
    }

    func testALinkInPlaceOfTheFolderOrTheFileIsRefused() throws {
        let elsewhere = top.appendingPathComponent("elsewhere").path
        try FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: false)
        XCTAssertEqual(symlink(elsewhere, agents), 0)
        XCTAssertEqual(AgentJobFileWriter.write(contents, homeDirectory: top.path, uid: me), .failure(.linkInTheWay))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere), [], "nothing written through the link")
        XCTAssertEqual(unlink(agents), 0)
        try FileManager.default.createDirectory(atPath: agents, withIntermediateDirectories: false)
        let aimed = top.appendingPathComponent("aimed").path
        XCTAssertEqual(symlink(aimed, target), 0)
        XCTAssertEqual(AgentJobFileWriter.write(contents, homeDirectory: top.path, uid: me), .failure(.linkInTheWay))
        XCTAssertFalse(FileManager.default.fileExists(atPath: aimed), "nothing written where the link points")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: agents), ["dev.lumen.agent.plist"])
    }

    func testWhatIsNotTheUsersIsRefused() throws {
        // The owner checked is the one given: another user's folder (here, one of this user's,
        // judged as another user's) is left alone.
        XCTAssertEqual(AgentJobFileWriter.write(contents, homeDirectory: top.path, uid: me &+ 1), .failure(.notTheUsers))
        // The folder was made (it was the user's to make), and nothing is in it.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: agents), [])
        // Something that is not a file under the file's name.
        try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: false)
        XCTAssertEqual(AgentJobFileWriter.write(contents, homeDirectory: top.path, uid: me), .failure(.notAFile))
        // A folder that is not one.
        try FileManager.default.removeItem(atPath: agents)
        XCTAssertTrue(FileManager.default.createFile(atPath: agents, contents: Data()))
        XCTAssertEqual(AgentJobFileWriter.write(contents, homeDirectory: top.path, uid: me), .failure(.notAFolder))
    }

    func testAHomeThatIsNotThereOrNotAbsoluteIsRefused() {
        XCTAssertEqual(AgentJobFileWriter.write(contents, homeDirectory: "relative/home", uid: me), .failure(.noHome))
        XCTAssertEqual(AgentJobFileWriter.write(contents, homeDirectory: "", uid: me), .failure(.noHome))
        XCTAssertEqual(AgentJobFileWriter.write(contents, homeDirectory: top.path + "/missing", uid: me), .failure(.cannotWrite(errno: ENOENT)))
    }

    func testTheReaderReadsAPlainFileAndSaysWhyNotOtherwise() throws {
        XCTAssertEqual(AgentJobFileReader.read(top.path + "/none"), .failed(errno: ENOENT))
        XCTAssertEqual(AgentJobFileWriter.write(contents, homeDirectory: top.path, uid: me), .success(target))
        XCTAssertEqual(AgentJobFileReader.read(target), .contents(contents))
        XCTAssertEqual(AgentJobFileReader.read(agents), .failed(errno: EISDIR))
        let big = top.path + "/big"
        XCTAssertTrue(FileManager.default.createFile(atPath: big, contents: Data(count: AgentJobFileReader.limit + 1)))
        XCTAssertEqual(AgentJobFileReader.read(big), .failed(errno: EFBIG))
    }

    // MARK: Putting it back

    func testPuttingItBackWritesThenLoadsOnlyWhatTheSwitchAllows() {
        var written: [Data] = []
        var loaded: [String] = []
        var asked = 0
        func perform(refusal: AgentJobRestore.Refusal? = nil, contents: Data? = Data("job".utf8),
                     write: AgentJobFileWriter.Result = .success("/Users/someone/Library/LaunchAgents/dev.lumen.agent.plist"),
                     switchedOff: Bool? = false, launchdTakesIt: Bool = true, launchdHasIt: Bool = true) -> AgentJobRestore.Outcome {
            AgentJobRestore.perform(refusal: refusal, contents: contents, switchedOff: switchedOff,
                                    write: { written.append($0); return write },
                                    bootstrap: { loaded.append($0); return launchdTakesIt },
                                    launchdHasIt: { asked += 1; return launchdHasIt })
        }
        XCTAssertEqual(perform(), .written(.loaded))
        XCTAssertEqual(written, [Data("job".utf8)])
        XCTAssertEqual(loaded, ["/Users/someone/Library/LaunchAgents/dev.lumen.agent.plist"])
        XCTAssertEqual(asked, 1, "launchd is asked whether it has the job after the load")
        XCTAssertEqual(perform(launchdTakesIt: false), .written(.notLoaded))
        XCTAssertEqual(asked, 1, "nothing to ask after a refusal")
        // bootstrap said yes, and launchd does not have the job: not restored.
        XCTAssertEqual(perform(launchdHasIt: false), .written(.notLoaded))
        // The user's switch is never overruled, nor guessed: written, not loaded.
        loaded = []
        XCTAssertEqual(perform(switchedOff: true), .written(.switchedOff))
        XCTAssertEqual(perform(switchedOff: nil), .written(.switchUnread))
        XCTAssertEqual(loaded, [])
        // Refused, or nothing to write: nothing written, nothing loaded.
        written = []
        XCTAssertEqual(perform(refusal: .notTheInstalledCopy), .refused(.notTheInstalledCopy))
        XCTAssertEqual(perform(contents: nil), .refused(.cannotRender))
        XCTAssertEqual(written, [])
        XCTAssertEqual(perform(write: .failure(.linkInTheWay)), .notWritten(.linkInTheWay))
        XCTAssertEqual(loaded, [])
    }

    func testTheOutcomeIsLoggedByLabelsAndAnsweredToTheWindow() {
        let outcomes: [AgentJobRestore.Outcome] = [.written(.loaded), .written(.notLoaded), .written(.switchedOff), .written(.switchUnread),
                                                   .refused(.notTheInstalledCopy), .refused(.helperNotInstalled), .refused(.jobNotMissing),
                                                   .refused(.cannotRender), .notWritten(.cannotWrite(errno: EACCES)), .notWritten(.linkInTheWay),
                                                   .notWritten(.noHome)]
        for outcome in outcomes {
            XCTAssertFalse(outcome.logText.contains("/"), outcome.logText)
            XCTAssertFalse(outcome.logText.isEmpty)
        }
        XCTAssertEqual(Set(outcomes.map(\.logText)).count, outcomes.count, "each outcome said apart")
        XCTAssertEqual(AgentJobRestore.Outcome.notWritten(.cannotWrite(errno: EACCES)).logText, "not written: errno \(EACCES)")
        // The window is told what launchd did: "restored" is for a job launchd has after the load only.
        XCTAssertEqual(WindowModel.restoreAnswer(.written(.loaded)), .jobRestore(.loaded))
        XCTAssertEqual(WindowModel.restoreAnswer(.written(.switchedOff)), .jobRestore(.switchedOff))
        XCTAssertEqual(WindowModel.restoreAnswer(.written(.notLoaded)), .jobRestore(.notLoaded))
        XCTAssertEqual(WindowModel.restoreAnswer(.written(.switchUnread)), .jobRestore(.switchUnread))
        XCTAssertEqual(WindowModel.restoreAnswer(.refused(.notTheInstalledCopy)), .jobRestore(nil))
        XCTAssertEqual(WindowModel.restoreAnswer(.notWritten(.linkInTheWay)), .jobRestore(nil))
    }

    func testOnlyACopyThatCouldEverPutItBackIsOfferedTo() {
        XCTAssertTrue(AgentJobRestore.couldRestore(bundlePath: "/Applications/ZoneCloak.app", helperInstalled: true))
        XCTAssertTrue(AgentJobRestore.couldRestore(bundlePath: "/Applications/ZoneCloak.app/", helperInstalled: true))
        XCTAssertFalse(AgentJobRestore.couldRestore(bundlePath: "/Users/someone/Downloads/ZoneCloak.app", helperInstalled: true))
        XCTAssertFalse(AgentJobRestore.couldRestore(bundlePath: "/Applications/ZoneCloak.app", helperInstalled: false))
    }

    func testAHomeIsAFullPathOtherThanTheRootDirectory() {
        XCTAssertEqual(LaunchPolicy.usableHome("/Users/someone"), "/Users/someone")
        XCTAssertEqual(LaunchPolicy.usableHome("/Users/someone//"), "/Users/someone")
        for none in ["/", "//", "", "relative/home", nil] as [String?] {
            XCTAssertNil(LaunchPolicy.usableHome(none), String(describing: none))
        }
    }
}
