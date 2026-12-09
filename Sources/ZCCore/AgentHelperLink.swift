import Foundation

// How the agent reaches the root helper (0.3.0, spec v2 §0 and §4), the decisions only: the
// macOS layer (ZCMac/HelperClient.swift) makes the connection.
//
// - The Mach service is looked up in the system domain only (`.privileged`): a job of the user's
//   own could otherwise hold the name in the user's domain (H1-9).
// - Every message must come from code whose cdhash is the helper's own, as the installer pinned it
//   into a file only root can write (`cdhash H"<pin>"`, H1). Without a pin of the right form there
//   is no connection: the helper is taken as not there.
// - Every request has a time limit; an answer that does not come is the helper not answering.

public enum AgentHelperLink {
    /// The helper's launchd label and Mach service (spec v2 §0; WP2's `HelperNames.machService`).
    public static let machService = "dev.lumen.helper"
    /// The helper's own cdhash, which the agent pins: root:wheel 0644 in a root-owned 0755 directory.
    public static let pinFile = "/Library/Application Support/dev.lumen.helper.pub/helper.pin"
    /// The Objective-C name of the one-method protocol, the same on both sides.
    public static let protocolName = "DevLumenHelperProtocol"

    /// The requirement for a pin file's text: `cdhash H"<40 hex>"`, the digits in lower case.
    /// `nil` for anything else (a missing, empty or tampered file), so that nothing is answered.
    public static func requirement(pinText: String) -> String? {
        let digits = pinText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard digits.utf8.count == 40, digits.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return "cdhash H\"\(digits)\""
    }

    /// Whether the pin file may be believed: a plain file of root's that nobody else can write.
    /// (Its directory is root's too; the installer made both.)
    public static func pinFileIsTrusted(ownerUID: UInt32, mode: UInt32, isRegularFile: Bool) -> Bool {
        isRegularFile && ownerUID == 0 && mode & 0o022 == 0
    }

    /// How long a request may wait for its answer. An administrator's request waits for the
    /// dialog; the self-test reads a few system tools as root.
    public static func timeout(for request: HelperRequest) -> Double {
        switch request {
        // The helper waits for the administrator's dialog for as long as it stays open; giving
        // up earlier would say "nothing changed" before a late approval changes it, and keep
        // every new request refused meanwhile (field review W6).
        case .admin: return 3600
        case .selfTest: return 60
        // The helper copies and hashes up to 64 MiB, unpacks it and has codesign verify the
        // bundle before it answers.
        case .installUpdate: return 180
        // The helper reads one file as root.
        case .listSavedWiFi: return 15
        case .status, .heartbeat, .submitExit, .sessionEnding, .sessionResumed: return 5
        }
    }
}
