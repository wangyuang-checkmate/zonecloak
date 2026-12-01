import Darwin
import Foundation

/// Runs the system's tools for the helper: always a fixed absolute path and an argument array
/// (never a shell, so no value can become a command), a clean environment, and a time limit after
/// which the tool is killed. Nothing a tool prints is logged here: its output may hold a value
/// (a zone, a city, a computer name, a network service's name), and the caller decides what of it
/// may go into the log.
///
/// Blocking: never call it on the helper's core queue.
enum Runner {
    struct Result {
        var status: Int32
        var output: String
        var errors: String
        var timedOut: Bool

        var succeeded: Bool { status == 0 && !timedOut }

        static let failedToStart = Result(status: -1, output: "", errors: "", timedOut: false)
    }

    /// The environment every tool gets: the system's own folders, and the C locale, so that what
    /// the tools print is the wording the parsers know.
    static let environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LC_ALL": "C"]

    static func run(_ path: String, _ arguments: [String], timeout: Double = 20, input: Data? = nil) -> Result {
        guard path.hasPrefix("/") else { return .failedToStart }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        let stdin = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        let ended = DispatchSemaphore(value: 0)
        let state = RunState()
        process.terminationHandler = { _ in
            state.end()
            ended.signal()
        }
        do {
            try process.run()
        } catch {
            return .failedToStart
        }
        if let input = input {
            stdin.fileHandleForWriting.write(input)
            try? stdin.fileHandleForWriting.close()
        }
        // The limit: SIGTERM, then SIGKILL a moment later. A killed tool closes its output. Neither
        // goes out once the tool has ended: its pid is free then, and root's signal would reach
        // whatever process takes it next.
        let pid = process.processIdentifier
        let deadline = DispatchWorkItem {
            guard state.timeOut() else { return }
            kill(pid, SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if !state.hasEnded { kill(pid, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + max(0.1, timeout), execute: deadline)
        // Both streams are drained at once, so that a tool filling one of them cannot stall.
        let errorData = Collected()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            errorData.data = errors.fileHandleForReading.readDataToEndOfFile()
            drained.signal()
        }
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        ended.wait()
        deadline.cancel()
        return Result(status: process.terminationStatus, output: String(decoding: outputData, as: UTF8.self),
                      errors: String(decoding: errorData.data, as: UTF8.self), timedOut: state.timedOut)
    }

    /// What one stream gave, filled on the queue that drains it and read after the semaphore.
    private final class Collected: @unchecked Sendable {
        var data = Data()
    }

    /// Whether the tool has ended (its termination handler ran) and whether the limit struck first,
    /// set from the threads of the handler and of the timer and read from the caller's.
    private final class RunState: @unchecked Sendable {
        private let lock = NSLock()
        private var ended = false
        private var limitStruck = false

        func end() {
            lock.lock()
            ended = true
            lock.unlock()
        }

        /// Marks the limit as struck, unless the tool has ended already: `false` then, and nothing
        /// is to be signalled.
        func timeOut() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !ended else { return false }
            limitStruck = true
            return true
        }

        var hasEnded: Bool {
            lock.lock()
            defer { lock.unlock() }
            return ended
        }

        var timedOut: Bool {
            lock.lock()
            defer { lock.unlock() }
            return limitStruck
        }
    }
}
