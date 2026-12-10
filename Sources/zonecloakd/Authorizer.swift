import Darwin
import Foundation
import Security
import ZCCore

/// The administrator check of every administrative request (spec v2 §0 and §2.2; review:
/// authz-timeout0-cannot-preauthorize, admin-auth-cannot-succeed).
///
/// The agent sends the 32-byte external form of an empty AuthorizationRef (no rights, no dialog)
/// and keeps the reference alive until the reply. The helper turns it back into a reference and
/// asks authd for the right `dev.lumen.helper.manage` = {class: user, group: admin, timeout: 0,
/// shared: false} with ExtendRights and InteractionAllowed: authd shows its dialog in the agent's
/// session (the token's), with a prompt that names ZoneCloak and the action, and the credential
/// is never kept (timeout 0; DestroyRights both in the call and when the reference is freed, so
/// that nothing stays on the token or in the session). Anything but success is a refusal.
///
/// The call blocks while the dialog is open: it runs on its own queue, never on the core queue and
/// never inside a freeze or a thaw; one at a time (a second request meanwhile is refused).
///
/// CI only: `HelperNames.ciAuthFile` (root 0600, "user\npassword") puts a throwaway
/// administrator's name and password into the authorization environment, so that the administrative
/// path runs on a runner with nobody at the keyboard. Only root can create that file; on a user's
/// Mac it never exists, and the helper never writes it.
enum Authorizer {
    static let queue = DispatchQueue(label: "dev.lumen.helper.authorization")

    /// The prompt in the dialog: what is asked, in Chinese and English (the helper does not know the
    /// user's language).
    static func prompt(for request: AdminRequest) -> String {
        let action: String
        switch request {
        case .setProtected: action = "更改受保护的应用 / change the protected apps"
        case .setEnabled(true): action = "打开保护 / turn protection on"
        case .setEnabled(false): action = "关闭保护 / turn protection off"
        case .manualZone(nil): action = "让时区重新跟随出口 / let the zone follow the exit again"
        case .manualZone: action = "手动设定时区 / set the zone by hand"
        case .applyFixes: action = "更改隐私修正 / change the privacy fixes"
        case .restoreAll: action = "还原这台 Mac / restore this Mac"
        case .forgetWiFiNetworks: action = "忘记已存储的无线局域网 / forget saved Wi-Fi networks"
        case .pauseTunnelGuard(0): action = "恢复阻断隧道外的流量 / block traffic outside the tunnel again"
        case .pauseTunnelGuard: action = "暂时放行隧道外的流量 / pause the tunnel guard for a login page"
        case .resetBrowserCountry: action = "清除浏览器记住的国家 / reset a browser's remembered country"
        }
        return "ZoneCloak: " + action
    }

    /// Whether an administrator authorised this request. Blocking.
    static func check(_ authorization: AdminAuthorization, for request: AdminRequest) -> Bool {
        guard authorization.isWellFormed else { return false }
        var external = AuthorizationExternalForm()
        guard MemoryLayout<AuthorizationExternalForm>.size == AdminAuthorization.externalFormLength else { return false }
        _ = withUnsafeMutableBytes(of: &external) { target in
            authorization.externalForm.copyBytes(to: target.bindMemory(to: UInt8.self), count: AdminAuthorization.externalFormLength)
        }
        var reference: AuthorizationRef?
        guard AuthorizationCreateFromExternalForm(&external, &reference) == errAuthorizationSuccess, let authorizationRef = reference else {
            return false
        }
        defer { AuthorizationFree(authorizationRef, [.destroyRights]) }

        // Every C string the call reads lives until it returns.
        var strings: [UnsafeMutablePointer<CChar>] = []
        defer { strings.forEach { free($0) } }
        func c(_ text: String) -> UnsafeMutablePointer<CChar> {
            let pointer = strdup(text)!
            strings.append(pointer)
            return pointer
        }
        func item(_ name: String, _ value: String?) -> AuthorizationItem {
            guard let value = value else { return AuthorizationItem(name: c(name), valueLength: 0, value: nil, flags: 0) }
            let bytes = c(value)
            return AuthorizationItem(name: c(name), valueLength: strlen(bytes), value: UnsafeMutableRawPointer(bytes), flags: 0)
        }

        var rightItems = [item(HelperNames.right, nil)]
        var environmentItems = [item(kAuthorizationEnvironmentPrompt, prompt(for: request))]
        if let (user, password) = ciCredentials() {
            environmentItems.append(item(kAuthorizationEnvironmentUsername, user))
            environmentItems.append(item(kAuthorizationEnvironmentPassword, password))
        }
        let status = rightItems.withUnsafeMutableBufferPointer { rightsBuffer -> OSStatus in
            environmentItems.withUnsafeMutableBufferPointer { environmentBuffer -> OSStatus in
                var rights = AuthorizationRights(count: UInt32(rightsBuffer.count), items: rightsBuffer.baseAddress)
                var environment = AuthorizationEnvironment(count: UInt32(environmentBuffer.count), items: environmentBuffer.baseAddress)
                return AuthorizationCopyRights(authorizationRef, &rights, &environment, [.extendRights, .interactionAllowed, .destroyRights], nil)
            }
        }
        return status == errAuthorizationSuccess
    }

    /// The CI administrator, when root put the file there.
    private static func ciCredentials() -> (String, String)? {
        guard let text = RootFiles.text(HelperNames.ciAuthFile) else { return nil }
        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard lines.count == 2, !lines[0].isEmpty, !lines[1].isEmpty else { return nil }
        return (lines[0], lines[1].trimmingCharacters(in: .newlines))
    }
}
