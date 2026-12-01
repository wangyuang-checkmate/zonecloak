import AppKit

/// Reports go onto the clipboard for a minute only. They hold conclusions, not names or
/// addresses, but they still say how this Mac is set up: they stay on this Mac (no Universal
/// Clipboard), are marked so that clipboard managers neither keep nor show them (the convention
/// of nspasteboard.org), and are taken off again unless something else was copied meanwhile.
enum Clipboard {
    static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let lifetime: TimeInterval = 60

    static func putForAMoment(_ text: String) {
        let board = NSPasteboard.general
        _ = board.prepareForNewContents(with: .currentHostOnly)
        _ = board.setString(text, forType: .string)
        _ = board.setData(Data(), forType: transient)
        _ = board.setData(Data(), forType: concealed)
        let count = board.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime) {
            // Only what was put here: anything copied since is left alone.
            if board.changeCount == count { _ = board.clearContents() }
        }
    }
}
