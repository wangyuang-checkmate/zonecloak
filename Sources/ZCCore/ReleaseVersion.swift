import Foundation

// Versions as the updater compares them (0.4.0). Two kinds, both read strictly: a version of
// ZoneCloak ("0.4.1", "0.4.1-dev"), and a version of macOS ("15.0", "26.7.1"). They come from
// places nobody vouches for (the update channel's manifest, an Info.plist inside an archive that
// is still being judged), and what is read from them ends up in an address, in a file name and in
// the helper's log. So anything that is not exactly the form is no version at all: nothing is
// trimmed, completed or guessed.

/// A version of ZoneCloak: `x.y.z`, optionally followed by `-suffix`.
///
/// Why the rules are this narrow:
/// - Three numbers of at most four digits, written without leading zeros: the text of a version is
///   then the only text that version has, and it can go into the address of a release and into a
///   command the user pastes (`WindowModel.installCommand` takes the same form).
/// - A release has no suffix. A suffixed version ("-dev", "-ci") is a build on the way to the
///   release of the same numbers, so it is LOWER than that release: a development build is
///   updated to the release, and no release is ever replaced by a build that is not one.
/// - No build metadata ("+..."), no "v" in front, no fourth number: none is ever published.
public struct ReleaseVersion: Equatable, Hashable, Sendable, Comparable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    /// What follows the "-", without it; `nil` for a release.
    public let suffix: String?

    /// The most digits one number has, and the most characters a suffix has.
    static let maxDigits = 4
    static let maxSuffix = 24

    /// The version a text states, or `nil` for anything that is not exactly one.
    public init?(_ text: String) {
        // The longest text a version has: three numbers, two dots, the dash and the suffix.
        guard !text.isEmpty, text.utf8.count <= 3 * ReleaseVersion.maxDigits + 3 + ReleaseVersion.maxSuffix else { return nil }
        let core: Substring
        var suffix: String?
        if let dash = text.firstIndex(of: "-") {
            core = text[..<dash]
            let rest = text[text.index(after: dash)...]
            guard ReleaseVersion.isSuffix(rest) else { return nil }
            suffix = String(rest)
        } else {
            core = text[...]
        }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard let number = ReleaseVersion.number(part) else { return nil }
            numbers.append(number)
        }
        major = numbers[0]
        minor = numbers[1]
        patch = numbers[2]
        self.suffix = suffix
    }

    /// Digits only, at most four, and no zero in front of another digit.
    static func number(_ text: Substring) -> Int? {
        let bytes = Array(text.utf8)
        guard !bytes.isEmpty, bytes.count <= maxDigits, bytes.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
        if bytes.count > 1 && bytes[0] == 48 { return nil }
        return bytes.reduce(0) { $0 * 10 + Int($1 - 48) }
    }

    /// Letters and digits, with single dots or dashes between them ("dev", "ci-2", "rc.1").
    static func isSuffix(_ text: Substring) -> Bool {
        let bytes = Array(text.utf8)
        guard !bytes.isEmpty, bytes.count <= maxSuffix else { return false }
        func plain(_ byte: UInt8) -> Bool { (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) }
        guard plain(bytes[0]), plain(bytes[bytes.count - 1]) else { return false }
        var separatorBefore = false
        for byte in bytes {
            if plain(byte) {
                separatorBefore = false
            } else {
                guard byte == 45 || byte == 46, !separatorBefore else { return false }
                separatorBefore = true
            }
        }
        return true
    }

    /// A release: no suffix. Only a release is ever installed by the updater.
    public var isRelease: Bool { suffix == nil }

    /// The three numbers alone ("0.4.1").
    public var core: String { "\(major).\(minor).\(patch)" }

    /// The version as it was written: the form allows one spelling only.
    public var description: String { suffix.map { core + "-" + $0 } ?? core }

    /// By the numbers; with the same numbers a suffixed version is below the release. Two suffixes
    /// of the same numbers are ordered as text, only so that the order is a total one: neither is
    /// a release, and the updater installs neither.
    public static func < (a: ReleaseVersion, b: ReleaseVersion) -> Bool {
        if a.major != b.major { return a.major < b.major }
        if a.minor != b.minor { return a.minor < b.minor }
        if a.patch != b.patch { return a.patch < b.patch }
        switch (a.suffix, b.suffix) {
        case (nil, nil): return false
        case (nil, _?): return false
        case (_?, nil): return true
        case (let x?, let y?): return x < y
        }
    }
}

/// A version of macOS as `sw_vers` and an Info.plist's `LSMinimumSystemVersion` write it: one to
/// three numbers. Missing numbers count as zero, so "15" and "15.0.0" are the same system.
public struct SystemVersion: Equatable, Hashable, Sendable, Comparable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init?(_ text: String) {
        guard !text.isEmpty, text.utf8.count <= 14 else { return nil }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard let number = ReleaseVersion.number(part) else { return nil }
            numbers.append(number)
        }
        while numbers.count < 3 { numbers.append(0) }
        major = numbers[0]
        minor = numbers[1]
        patch = numbers[2]
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (a: SystemVersion, b: SystemVersion) -> Bool {
        if a.major != b.major { return a.major < b.major }
        if a.minor != b.minor { return a.minor < b.minor }
        return a.patch < b.patch
    }
}
