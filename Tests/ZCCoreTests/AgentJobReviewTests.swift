import XCTest
@testable import ZCCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Review of the 0.4.2 job-file change (review/job-fix-tests): cases the change's own tests leave
/// out. Each test fails on the change as reviewed.
final class AgentJobReviewTests: XCTestCase {
    private let program = "/Applications/ZoneCloak.app/Contents/MacOS/zonecloak"
    private let home = "/Users/someone"
    private var jobPath: String { home + "/Library/LaunchAgents/dev.lumen.agent.plist" }
    private var usualState: URL {
        URL(fileURLWithPath: home + "/Library/Application Support/ZoneCloak", isDirectory: true)
    }

    private func jobText(program: String) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Label</key><string>dev.lumen.agent</string>
        <key>ProgramArguments</key><array><string>\(program)</string></array></dict></plist>
        """.utf8)
    }

    // MARK: A job launchd has is judged by the file launchd loaded

    /// launchd has the job, loaded from a file whose program is gone (an old copy in
    /// ~/Applications); another file of the agent's job, whose program is there, lies in the passwd
    /// home. launchd runs what it loaded, not the other file: its job cannot run the agent, and a
    /// copy that hands over to it (it leaves, `launchctl kickstart` starts a program that is not
    /// there) leaves nobody as the agent. The reading takes the passwd home's file because its
    /// program runs (`LaunchPolicy.lookForJobFile`), and so the hand-over's "its program is there"
    /// is checked against a file launchd does not use.
    func testALoadedJobIsJudgedByTheFileLaunchdLoadedNotABetterOneElsewhere() {
        let loadedFrom = "/Volumes/Old/someone/Library/LaunchAgents/dev.lumen.agent.plist"
        let gone = home + "/Applications/ZoneCloak.app/Contents/MacOS/zonecloak"
        let printed = """
        gui/501/dev.lumen.agent = {
        \tactive count = 0
        \tpath = \(loadedFrom)
        \ttype = LaunchAgent
        \tstate = spawn scheduled

        \tprogram = \(gone)
        \tlast exit code = 78: EX_CONFIG
        }
        """
        let files = [loadedFrom: jobText(program: gone), jobPath: jobText(program: program)]
        let executable: (String) -> Bool = { $0 == self.program }
        let job = AgentJob.read(printed: (0, printed), disabledListing: (0, ""), passwdHome: home, processHome: home,
                                readFile: { files[$0].map { .contents($0) } ?? .failed(errno: ENOENT) }, isExecutable: executable)
        XCTAssertTrue(job.loaded)
        XCTAssertFalse(job.running)
        XCTAssertEqual(job.file?.program, gone, "the job launchd has runs the program of the file launchd loaded")
        XCTAssertFalse(LaunchPolicy.jobRunsTheAgent(job, stateHome: usualState, homeDirectory: home, isExecutable: executable),
                       "a copy would leave the agent to a job whose program is not there")
    }

    // MARK: The root directory is no home

    /// The installer refuses a HOME of "/" ("There is no usable HOME": `case "${HOME:-}" in /?*)`
    /// after one trailing slash is dropped). The app takes it for a home and names
    /// /Library/LaunchAgents, the folder of every user's agents, as the user's own: it looks for
    /// the job's file there, and writes there when that folder is the uid's.
    func testTheRootDirectoryIsNoHome() throws {
        XCTAssertEqual(LaunchPolicy.jobFileCandidates(launchdPath: nil, passwdHome: "/", processHome: nil).map(\.path), [],
                       "/Library/LaunchAgents is not the user's LaunchAgents folder")
        XCTAssertEqual(LaunchPolicy.jobFileCandidates(launchdPath: nil, passwdHome: "//", processHome: "/").map(\.path), [])
        // Nothing is written by this call on any machine: /Library/LaunchAgents is absent on Linux and
        // root's on a Mac, so the writer stops before it creates anything; only its answer is held.
        XCTAssertEqual(AgentJobFileWriter.write(Data("<plist/>\n".utf8), homeDirectory: "/", uid: UInt32(getuid()) &+ 1),
                       .failure(.noHome))
    }
}
