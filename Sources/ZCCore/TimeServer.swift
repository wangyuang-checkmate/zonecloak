import Foundation

// The network time server (0.4.5, `FixID.neutralTimeServer`).
//
// macOS asks one network time server, named in its settings (`systemsetup -getnetworktimeserver`,
// timed's preferences), which any app can read. Apple sets a regional one in some places
// ("time.asia.apple.com", "time.euro.apple.com"), and people in some countries set a local one
// ("ntp.aliyun.com", "cn.pool.ntp.org"): either names a region. While the fix is wanted, a server
// that names a region becomes Apple's neutral one, "time.apple.com", which answers everywhere. A
// server that names none (a company's own) is the user's and stays. Taking the fix back is
// three-way (`FixPlan.restore`): the original goes back only while the setting still holds
// "time.apple.com".
//
// No description here shows a server's name: it is the user's setting, and it names a region.
//
// Where the setting lives (0.4.5 spike P4, macOS 15, 26 and 27): `/etc/ntp.conf`, root's, 0644,
// so any app reads every server in it, not only the first one systemsetup names; and
// `systemsetup -setnetworktimeserver` replaces the whole file with one "server <name>" line (the
// runners had six). So the fix reads, records and judges the file, and taking it back writes the
// recorded file back as it was (`FixCommand.timeServerFile`), after systemsetup has been told its
// first server, so that timed hears of the change.

public enum TimeServer {
    /// Apple's server for everywhere.
    public static let neutral = "time.apple.com"

    /// The longest host name a setting may hold (RFC 1035), and the most servers one may list.
    static let maxLength = 253
    static let maxServers = 4

    /// The file the servers are kept in.
    public static let file = "/etc/ntp.conf"
    /// The most of it the fix records: a file this long is no list of time servers.
    static let maxFileBytes = 4096
    /// The file once the fix stands, as systemsetup writes it.
    public static let ours = "server \(neutral)\n"

    /// The file as the fix reads it: `nil` when it cannot be (missing, too long, not text) — never
    /// changed then. A file that names Apple's neutral server alone reads as `ours`, whatever its
    /// comments or spacing, so that the fix's own setting is recognised.
    public static func reading(fileText text: String?) -> String? {
        guard let text = text, text.utf8.count <= maxFileBytes,
              !text.unicodeScalars.contains(where: { $0.value < 32 && $0 != "\n" && $0 != "\t" && $0 != "\r" || $0.value == 127 }) else {
            return nil
        }
        return servers(inFile: text) == [neutral] ? ours : text
    }

    /// The servers of the file, in order: the hosts of its "server" and "pool" lines.
    public static func servers(inFile text: String) -> [String] {
        text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).compactMap { line in
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard words.count >= 2, words[0] == "server" || words[0] == "pool" else { return nil }
            var host = words[1].lowercased()
            if host.hasSuffix(".") { host.removeLast() }
            return host
        }
    }

    /// The step that puts a recorded file back: systemsetup alone when the file is one server
    /// line systemsetup writes the same; otherwise the file itself (`FixCommand.timeServerFile`).
    public static func restoreCommand(fileText text: String) -> FixCommand? {
        let hosts = servers(inFile: text)
        if hosts.count == 1, text == "server \(hosts[0])\n", let arguments = arguments(setting: hosts[0]) {
            return .run(path: "/usr/sbin/systemsetup", arguments: arguments)
        }
        guard reading(fileText: text) != nil else { return nil }
        return .timeServerFile(text: text, first: hosts.first(where: isHostName))
    }

    /// The server named in systemsetup's answer ("Network Time Server: time.apple.com"); `nil`
    /// when the answer names none or names something that is no host name (or list of them): such
    /// a setting is not one the fix could put back, so it is never changed.
    public static func parse(_ output: String) -> String? {
        for line in output.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let text = line.trimmingCharacters(in: .whitespaces)
            let prefix = "Network Time Server:"
            guard text.hasPrefix(prefix) else { continue }
            let value = text.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            return isSetting(value) ? value : nil
        }
        return nil
    }

    /// Whether `text` is one host name, or a few separated by commas, as systemsetup takes them.
    public static func isSetting(_ text: String) -> Bool {
        let hosts = servers(text)
        return !hosts.isEmpty && hosts.count <= maxServers && text.utf8.count <= maxLength * maxServers && hosts.allSatisfy(isHostName)
    }

    /// A host name: letters, digits and hyphens in labels of 1 to 63, separated by dots, not
    /// starting with a hyphen (systemsetup would read one as an option).
    public static func isHostName(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= maxLength, !host.hasPrefix("-") else { return false }
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        return !labels.isEmpty && labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.unicodeScalars.allSatisfy { ($0.value >= 48 && $0.value <= 57) || ($0.value >= 65 && $0.value <= 90)
                    || ($0.value >= 97 && $0.value <= 122) || $0 == "-" }
        }
    }

    /// The servers of a setting, in order, lower case, without a trailing dot.
    static func servers(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == " " }).map { part in
            var host = part.trimmingCharacters(in: .whitespaces).lowercased()
            if host.hasSuffix(".") { host.removeLast() }
            return host
        }.filter { !$0.isEmpty }
    }

    /// The pool.ntp.org zones that name a continent.
    static let continents: Set<String> = ["africa", "asia", "europe", "north-america", "oceania", "south-america"]

    /// Providers whose servers are local to one country, whatever their top-level domain.
    static let regionalDomains = ["aliyun.com", "tencent.com", "tencentyun.com", "baidu.com", "huaweicloud.com", "ntsc.ac.cn",
                                  "nict.jp", "ntp.org.cn"]

    /// Whether the setting names a region: one of its servers is Apple's regional one
    /// ("time.asia.apple.com"), a country's or continent's pool ("cn.pool.ntp.org",
    /// "1.asia.pool.ntp.org"), a host under a country's top-level domain ("ntp.ntsc.ac.cn"), or a
    /// provider of one country (`regionalDomains`). Apple's neutral server, the global pool and
    /// anything else are not.
    public static func isRegional(_ setting: String) -> Bool {
        // The file (lines) or a setting as systemsetup takes it (one line, commas).
        let fileHosts = servers(inFile: setting)
        return (fileHosts.isEmpty ? servers(setting) : fileHosts).contains(where: hostIsRegional)
    }

    static func hostIsRegional(_ host: String) -> Bool {
        if host == neutral { return false }
        if host.hasSuffix(".apple.com") { return true }
        let labels = host.split(separator: ".").map(String.init)
        guard let top = labels.last else { return false }
        if top.count == 2, top.unicodeScalars.allSatisfy({ $0.value >= 97 && $0.value <= 122 }) { return true }
        if host.hasSuffix(".pool.ntp.org") {
            let zone = labels.dropLast(3).filter { !$0.allSatisfy(\.isNumber) }
            return zone.contains { ($0.count == 2 && $0.allSatisfy(\.isLetter)) || continents.contains($0) }
        }
        return regionalDomains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// What sets the server (`systemsetup -setnetworktimeserver`, no shell); `nil` for a setting
    /// that is not one (it is then never written).
    public static func arguments(setting: String) -> [String]? {
        isSetting(setting) ? ["-setnetworktimeserver", setting] : nil
    }
}
