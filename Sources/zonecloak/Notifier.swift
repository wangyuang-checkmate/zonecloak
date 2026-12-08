import Foundation
import UserNotifications
import ZCCore

/// Shows the agent's notifications (0.4.0) with the system's notification centre. What is said,
/// and when, is `NotificationPolicy`'s; this only posts it.
///
/// - Permission is asked for once, the first time something is to be said (never at launch). What
///   comes while the question is open waits for the answer; refused, nothing is posted in this
///   run (the menu-bar icon and the window already say what a notification would).
/// - A notification is posted under its stable identifier, so that a newer one of the same kind
///   replaces the older; what no longer holds is taken away from Notification Centre.
/// - The app is ad-hoc signed and runs without a Dock icon: whether the system grants it
///   notifications at all is [unverified] (CI records the answer). Nothing else depends on it.
@MainActor
final class Notifier {
    private enum Permission {
        case notAsked
        case asking
        case granted
        case refused
    }

    private var permission = Permission.notAsked
    /// What came while the question was open, newest last, one per identifier.
    private var waiting: [UserNotification] = []
    private let log: (String) -> Void

    init(log: @escaping (String) -> Void) {
        self.log = log
    }

    /// The centre, asked for only once there is something to say.
    private var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }

    func post(_ note: UserNotification) {
        switch permission {
        case .refused:
            return
        case .granted:
            deliver(note)
        case .asking:
            waiting = Array((waiting.filter { $0.id != note.id } + [note]).suffix(4))
        case .notAsked:
            permission = .asking
            waiting = [note]
            center.requestAuthorization(options: [.alert]) { [weak self] granted, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.answered(granted) }
                }
            }
        }
    }

    /// Takes delivered notifications away (a freeze that is over).
    func withdraw(_ identifiers: [String]) {
        guard !identifiers.isEmpty, permission == .granted else { return }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    private func answered(_ granted: Bool) {
        permission = granted ? .granted : .refused
        log(granted ? "notifications: allowed" : "notifications: not allowed; the menu-bar icon and the window say what they would")
        let due = waiting
        waiting = []
        guard granted else { return }
        for note in due { deliver(note) }
    }

    private func deliver(_ note: UserNotification) {
        if !note.replaces.isEmpty { center.removeDeliveredNotifications(withIdentifiers: note.replaces) }
        let content = UNMutableNotificationContent()
        content.title = note.title
        content.body = note.body
        // No trigger: now. The same identifier replaces what was posted under it.
        center.add(UNNotificationRequest(identifier: note.id, content: content, trigger: nil), withCompletionHandler: nil)
    }
}
