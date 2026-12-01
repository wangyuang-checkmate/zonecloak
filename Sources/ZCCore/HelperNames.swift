import Foundation

// The names and places of 0.3.0's system helper (spec v2 §0), in one place for the helper, the
// agent and the tests. The label is neutral on purpose: it names no product, no VPN and no time
// zone, and it is not Apple's prefix. Any app can list launch daemons, so the name is all a
// curious app learns from the listing.

public enum HelperNames {
    /// The launchd label, which is also the Mach service the agent looks up (in the system
    /// domain only: `.privileged`).
    public static let label = "dev.lumen.helper"
    public static let machService = label
    /// The authorization right every administrative request is checked against.
    public static let right = "dev.lumen.helper.manage"
    /// The Objective-C name of the one-method XPC protocol, the same on both sides:
    /// `send(_ request: Data, withReply reply: @escaping (Data) -> Void)`.
    public static let xpcProtocolName = "DevLumenHelperProtocol"

    /// The helper's program and its launch daemon, written by the installer only.
    public static let binary = "/Library/PrivilegedHelperTools/dev.lumen.helper"
    public static let plist = "/Library/LaunchDaemons/dev.lumen.helper.plist"

    /// Root's directory (root:wheel 0700). Nothing in it is readable by anyone else.
    public static let dataDirectory = "/Library/Application Support/dev.lumen.helper"
    /// The helper's record (0600): originals, protected apps, the accepted zone, frozen processes.
    public static let recordFile = dataDirectory + "/record.json"
    /// The fixes the administrator asked for and where each stands (0600).
    public static let fixesFile = dataDirectory + "/fixes.json"
    /// The agent's cdhash (0600, 40 hexadecimal digits), written by the installer.
    public static let pinFile = dataDirectory + "/pin"
    /// The uid of the user who installed the helper (0600), written by the installer from SUDO_UID.
    public static let ownerFile = dataDirectory + "/owner"
    /// CI only: "user\npassword" of a throwaway administrator, which the helper puts into the
    /// authorization environment so that the administrative path runs without a person. Only root
    /// can create it; on a user's Mac it never exists.
    public static let ciAuthFile = dataDirectory + "/ci-auth"
    /// Held (flock) by the running helper for its whole life, and by `admin` while it edits the
    /// record itself: one writer of the record at any time.
    public static let lockFile = dataDirectory + "/record.lock"
    /// Requests of `admin` to a running helper, and its replies (root-only files).
    public static let adminDirectory = dataDirectory + "/admin"
    public static let logDirectory = dataDirectory + "/log"
    public static let logFile = logDirectory + "/helper.log"

    /// The copy of the helper's own cdhash the agent pins (0644 in a 0755 directory): the agent
    /// cannot read root's directory, and must not keep the pin where it could replace it.
    public static let publicDirectory = "/Library/Application Support/dev.lumen.helper.pub"
    public static let helperPinFile = publicDirectory + "/helper.pin"

    /// The agent: the app, run by a LaunchAgent of the user's.
    public static let agentLabel = "dev.lumen.agent"
    public static let appBundle = "/Applications/ZoneCloak.app"
    public static let appExecutable = appBundle + "/Contents/MacOS/zonecloak"
    /// Where the signed helper travels inside the app bundle: staged by the installer from the
    /// downloaded copy, never run from there.
    public static let bundledHelper = "Contents/Library/Helpers/dev.lumen.helper"

    /// The words the helper's names must not contain: the product, a VPN, a zone or a time, or
    /// Apple's prefix.
    static let revealing = ["zonecloak", "vpn", "zone", "time", "tz", "com.apple"]
}
