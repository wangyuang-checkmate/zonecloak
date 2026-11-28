import Foundation

/// Parser for the buffer macOS returns from `sysctl {CTL_KERN, KERN_PROCARGS2, pid}`.
///
/// Layout, as built by `sysctl_procargsx` in XNU (bsd/kern/kern_sysctl.c,
/// https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_sysctl.c):
///
///     int32 argc | executable path, NUL | NUL padding | argc argument strings, each NUL-terminated
///           | environment strings, each NUL-terminated | ...
///
/// The kernel comments there say "Put processes argc as the first word in the copyout buffer" and
/// "The bare executable path may have multiple null bytes after it for alignment".
///
/// When the caller may not see the target's environment (System Integrity Protection is on and the
/// target is a restricted process), the kernel does not report an error: it simply ends the copy
/// after the last argument ("Adjust argslen and copy_end to make the copyout range extend to the
/// end of argv"). So a buffer with nothing after argv means "the environment could not be read",
/// never "the process has no TZ". Every app started through LaunchServices has some environment.
public enum ProcArgs {

    public struct Parsed: Equatable, Sendable {
        public var executablePath: String
        /// The argument vector, argv[0] included.
        public var argv: [String]
        public var environment: EnvRead
        /// The value of `__XPC_TZ`, when the environment was readable and carries it.
        public var xpcTZ: String?

        /// argv without argv[0]: what was passed on top of the executable itself.
        public var extraArgs: [String] { Array(argv.dropFirst()) }

        public init(executablePath: String, argv: [String], environment: EnvRead, xpcTZ: String?) {
            self.executablePath = executablePath
            self.argv = argv
            self.environment = environment
            self.xpcTZ = xpcTZ
        }
    }

    /// Returns `nil` when the buffer is not a well-formed KERN_PROCARGS2 result at all.
    /// Never traps on malformed input; bytes that are not valid UTF-8 are decoded lossily.
    public static func parse(_ bytes: [UInt8]) -> Parsed? {
        guard bytes.count > 4 else { return nil }
        // argc is a native-endian 32-bit integer; every Mac this runs on is little-endian.
        let raw = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
        let argc = Int(Int32(bitPattern: raw))
        guard argc >= 0, argc <= bytes.count else { return nil }

        var index = 4
        guard let pathEnd = nextTerminator(bytes, from: index) else { return nil }
        let path = String(decoding: bytes[index..<pathEnd], as: UTF8.self)
        index = pathEnd
        // One or more NUL bytes follow the executable path for alignment.
        while index < bytes.count, bytes[index] == 0 { index += 1 }

        var argv: [String] = []
        argv.reserveCapacity(argc)
        while argv.count < argc {
            guard index < bytes.count else { return nil }  // fewer argument strings than argc announces
            // An argument may be the empty string: then the terminator is found right at `index`.
            let end = nextTerminator(bytes, from: index) ?? bytes.count
            argv.append(String(decoding: bytes[index..<end], as: UTF8.self))
            index = min(end + 1, bytes.count)
        }

        var sawEnvironment = false
        var tz: String?
        var hasTZFILE = false
        var xpcTZ: String?
        while index < bytes.count {
            let end = nextTerminator(bytes, from: index) ?? bytes.count
            if end == index { break }  // an empty string ends the environment (zero padding follows)
            sawEnvironment = true
            let entry = bytes[index..<end]
            if let equals = entry.firstIndex(of: UInt8(ascii: "=")) {
                let name = String(decoding: entry[entry.startIndex..<equals], as: UTF8.self)
                let value = String(decoding: entry[(equals + 1)...], as: UTF8.self)
                // The first entry wins, as it does for getenv().
                switch name {
                case "TZ": if tz == nil { tz = value }
                case "TZFILE": hasTZFILE = true
                case "__XPC_TZ": if xpcTZ == nil { xpcTZ = value }
                default: break
                }
            }
            index = min(end + 1, bytes.count)
        }

        let environment: EnvRead = sawEnvironment ? .readable(tz: tz, hasTZFILE: hasTZFILE) : .unreadable
        return Parsed(executablePath: path, argv: argv, environment: environment, xpcTZ: sawEnvironment ? xpcTZ : nil)
    }

    private static func nextTerminator(_ bytes: [UInt8], from start: Int) -> Int? {
        var index = start
        while index < bytes.count {
            if bytes[index] == 0 { return index }
            index += 1
        }
        return nil
    }
}
