import Foundation

// "About ZoneCloak" (0.4.2): what the window says and offers, decided here so that it is tested
// on Linux; the macOS layer (`AboutWindow.swift`) only lays it out.
//
// 0.4.3 (r6-6 §3.6): a small plain window. Icon, name, version, tagline, one row of links
// ("Website · License · Privacy") and a footer ("© 2026 Wang Yu'ang · MIT License"). The
// acknowledgements are under "Third-Party Notices" in the License sheet; "Check for Updates…" is
// no link of the window (it is in the menu and Settings) but stays a command of it (`about.updates`).
//
// Every word comes from `Strings` (both languages). The privacy summary is checked against the
// code it describes (see `docs/DESIGN.md`, "关于 ZoneCloak"): change it only together with that.

/// What the About window shows, in one language.
public struct AboutContent: Equatable, Sendable {
    /// What a button of the window does.
    public enum Kind: Equatable, Sendable {
        /// Open the project's page in the browser (only an `https` address the build states).
        case openURL(String)
        /// Show the licence that ships with the app (`Contents/Resources/LICENSE.txt`).
        case viewLicense
        /// Show the privacy summary.
        case showPrivacy
        /// The update check of the Settings page (`windowActions(for:)`).
        case checkForUpdates
    }

    public struct Action: Equatable, Sendable {
        /// Where the window offers it (0.4.3).
        public enum Placement: String, Equatable, Sendable {
            /// In the row of links under the tagline.
            case link
            /// Not drawn in the window: a command of it (its menu, `debug about --press`).
            case command
        }

        public var id: String
        public var title: String
        public var kind: Kind
        public var enabled: Bool
        public var placement: Placement

        public init(id: String, title: String, kind: Kind, enabled: Bool = true, placement: Placement = .link) {
            self.id = id
            self.title = title
            self.kind = kind
            self.enabled = enabled
            self.placement = placement
        }
    }

    public var windowTitle: String
    public var name: String
    /// "Version 0.4.3 (81)": the app's `ZCVersion` and, when it adds something, its build number.
    public var version: String
    public var tagline: String
    public var copyright: String
    /// The licence's name.
    public var license: String
    /// The window's last line: "© 2026 Wang Yu'ang · MIT License".
    public var footer: String { copyright + " · " + license }
    /// The project's page; `nil` when the build does not state where it came from.
    public var website: String?
    public var actions: [Action]
    public var privacyTitle: String
    /// The privacy summary, one paragraph per entry.
    public var privacy: [String]
    public var licenseTitle: String
    /// Said in place of the licence text when the bundled file cannot be read.
    public var licenseMissing: String
    /// The third-party data the app embeds, in the License sheet under `noticesTitle`.
    public var acknowledgements: String
    /// "Third-Party Notices".
    public var noticesTitle: String
    /// The button that closes a sheet of the window.
    public var done: String

    public func action(_ id: String) -> Action? {
        actions.first { $0.id == id }
    }

    /// The app's name: a brand, the same in every language.
    public static let appName = "ZoneCloak"

    /// - Parameters:
    ///   - version: the app's `ZCVersion`.
    ///   - build: its `CFBundleVersion`; left out when empty or the same as `version`.
    ///   - repository: its `ZCRepository` ("owner/name"); anything else means no website.
    ///   - canCheckForUpdates: whether a check can start now (`UpdateView.canCheck`).
    public static func build(language: Language, version: String, build: String?, repository: String?,
                             canCheckForUpdates: Bool) -> AboutContent {
        func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String { Strings.text(key, language, parameters) }
        let number = build?.trimmingCharacters(in: .whitespaces) ?? ""
        let versionLine = number.isEmpty || number == version
            ? t(.abVersionOnly, ["version": version])
            : t(.abVersion, ["version": version, "build": number])
        let site = website(repository: repository)
        var actions: [Action] = []
        if let site = site { actions.append(Action(id: "about.website", title: t(.abWebsite), kind: .openURL(site))) }
        actions.append(Action(id: "about.license", title: t(.abViewLicense), kind: .viewLicense))
        actions.append(Action(id: "about.privacy", title: t(.abPrivacy), kind: .showPrivacy))
        actions.append(Action(id: "about.updates", title: t(.abCheckForUpdates), kind: .checkForUpdates, enabled: canCheckForUpdates,
                              placement: .command))
        return AboutContent(
            windowTitle: t(.abWindowTitle), name: appName, version: versionLine, tagline: t(.abTagline),
            copyright: t(.abCopyright), license: t(.abLicense), website: site, actions: actions,
            privacyTitle: t(.abPrivacy),
            privacy: [t(.abPrivacyNothing), t(.abPrivacyExit), t(.abPrivacyDNS), t(.abPrivacyUpdates), t(.abPrivacyLocal)],
            licenseTitle: t(.abLicense), licenseMissing: t(.abLicenseMissing), acknowledgements: t(.abAcknowledgements),
            noticesTitle: t(.abNotices), done: t(.abDone))
    }

    /// The project's page: the repository the build states, checked as the releases page is
    /// (`WindowModel.releasesAddress`), so that nothing but its two names ends up in the address.
    public static func website(repository: String?) -> String? {
        guard let releases = WindowModel.releasesAddress(repository: repository) else { return nil }
        return String(releases.dropLast("/releases".count))
    }

    /// What a button means for the main window. "Check for Updates" is the Settings page's own
    /// check: the window opens there, where the check shows how it goes, and asks first when the
    /// request would go out without the VPN (`WindowModel.updateGoesOffVPN`). The other buttons
    /// are the About window's own.
    public static func windowActions(for kind: Kind) -> [WindowAction] {
        switch kind {
        case .checkForUpdates: return [.go(.settings), .checkForUpdates]
        case .openURL, .viewLicense, .showPrivacy: return []
        }
    }

    /// The window as lines of text, for tests and `debug about`'s log: the window from top to
    /// bottom (a command not drawn in it is marked "(command)"), then the two sheets.
    public func render() -> [String] {
        var lines = ["# \(windowTitle)", name, version, tagline]
        for action in actions {
            var line = "[\(action.title)] \(action.id)"
            if case .openURL(let address) = action.kind { line += " → \(address)" }
            if !action.enabled { line += " (disabled)" }
            if action.placement == .command { line += " (command)" }
            lines.append(line)
        }
        lines.append(footer)
        lines.append("## \(privacyTitle)")
        lines.append(contentsOf: privacy)
        lines.append("## \(licenseTitle)")
        lines.append("### \(noticesTitle)")
        lines.append(acknowledgements)
        return lines
    }
}
