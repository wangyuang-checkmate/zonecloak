// ZCReadFile: can this app list a folder and read one file in it? (Q3, ci/spike/q1.sh)
//
//   open -n -g ZCReadFile.app --args --dir DIR --file FILE --out OUT
//
// Writes only booleans, counts and error codes: never a file name or a byte of what it read. A
// sandboxed copy cannot write OUT; it writes the same name into its container's temporary folder,
// where the script fetches it.
import Foundation

var dir: String?
var file: String?
var out: String?
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
    switch argument {
    case "--dir": dir = arguments.next()
    case "--file": file = arguments.next()
    case "--out": out = arguments.next()
    default: break
    }
}

func codes(_ error: Error) -> [String: Any] {
    let ns = error as NSError
    var result: [String: Any] = ["code": ns.code, "domain": ns.domain]
    if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
        result["posix"] = underlying.domain == NSPOSIXErrorDomain ? underlying.code : -1
    }
    return result
}

var report: [String: Any] = [:]
report["sandboxed"] = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
if let dir = dir {
    do {
        let names = try FileManager.default.contentsOfDirectory(atPath: dir)
        report["listOK"] = true
        report["listCount"] = names.count
    } catch {
        report["listOK"] = false
        report["listError"] = codes(error)
    }
    var isDirectory: ObjCBool = false
    report["dirExists"] = FileManager.default.fileExists(atPath: dir, isDirectory: &isDirectory)
}
if let file = file {
    report["fileExists"] = FileManager.default.fileExists(atPath: file)
    report["fileReadableByAccess"] = FileManager.default.isReadableFile(atPath: file)
    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: file))
        report["readOK"] = true
        report["readBytesPositive"] = !data.isEmpty
    } catch {
        report["readOK"] = false
        report["readError"] = codes(error)
    }
    // The same through POSIX, the way a C library inside an app would.
    let fd = open(file, O_RDONLY)
    report["posixOpenOK"] = fd >= 0
    if fd >= 0 { close(fd) } else { report["posixErrno"] = Int(errno) }
}
if let out = out, let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
    let url = URL(fileURLWithPath: out)
    if (try? data.write(to: url)) == nil {
        let fallback = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
        try? data.write(to: fallback)
    }
}
exit(0)
