import Foundation
import ServiceManagement

/// The app as a login item, through the system's own registry.
public enum LoginItem {
    /// Registered counts as "ours is there", whether or not the user has approved it yet.
    public static var isRegistered: Bool {
        let status = SMAppService.mainApp.status
        return status == .enabled || status == .requiresApproval
    }

    public static var needsApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    /// A short word for reports.
    public static var statusText: String {
        switch SMAppService.mainApp.status {
        case .enabled: return "enabled"
        case .requiresApproval: return "requires-approval"
        case .notRegistered: return "not-registered"
        case .notFound: return "not-found"
        @unknown default: return "unknown"
        }
    }

    public static func register() -> Bool {
        do {
            try SMAppService.mainApp.register()
            return true
        } catch {
            return isRegistered
        }
    }

    public static func unregister() -> Bool {
        do {
            try SMAppService.mainApp.unregister()
            return true
        } catch {
            return !isRegistered
        }
    }
}

extension LoginItem {
    /// Shows the page of System Settings where login items are allowed.
    public static func openSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
