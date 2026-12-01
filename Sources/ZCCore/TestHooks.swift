import Foundation

/// The test hooks of the agent (`zonecloak debug session-ending`, `session-resumed`): they drive
/// what the system's logout announcement drives, and so let the protected apps run while the
/// session is said to end. Any program of the user can run the command line, so the hooks work only
/// while root has put a marker into the helper's public folder (review HS-1): the end-to-end test
/// does, with sudo, and takes it away again; on a person's Mac it is never there.
public enum TestHooks {
    /// The marker: a regular file owned by root.
    public static let marker = HelperNames.publicDirectory + "/test-hooks"

    /// Whether the hooks are on: the marker is a regular file owned by root, in a folder owned by
    /// root that no one else may write. Links are not followed: a link to a file of root's is
    /// something anyone can make.
    public static func enabled(marker: String = TestHooks.marker,
                               attributes: (String) -> [FileAttributeKey: Any]? = { try? FileManager.default.attributesOfItem(atPath: $0) }) -> Bool {
        func owner(_ item: [FileAttributeKey: Any]) -> UInt? { (item[.ownerAccountID] as? NSNumber)?.uintValue }
        guard let file = attributes(marker), file[.type] as? FileAttributeType == .typeRegular, owner(file) == 0 else { return false }
        let folder = (marker as NSString).deletingLastPathComponent
        guard let directory = attributes(folder), directory[.type] as? FileAttributeType == .typeDirectory, owner(directory) == 0,
              let mode = (directory[.posixPermissions] as? NSNumber)?.intValue, mode & 0o022 == 0 else { return false }
        return true
    }
}
