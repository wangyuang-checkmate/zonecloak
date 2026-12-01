import Foundation

/// What a control of the main window does when it is used. Plain data: the window model says
/// which control carries which action, and that pairing is tested without a Mac. The views
/// only pass the action of the control that was clicked back to the model.
public enum WindowAction: Equatable, Sendable {
    // Moving about in the window
    case go(WindowPage)
    case setQuery(SearchField, String)
    case dismissMessage
    /// Answers the confirmation that is showing.
    case confirm
    case dismissConfirmation

    // The master switch and the zone
    case setEnabled(Bool)
    case setZone(ZoneID)

    // Apps and their rules
    case addApp(BundleID)
    /// Let the user pick an app that is not in the list.
    case pickOtherApp
    /// "follow", "real" or a zone, as on the command line.
    case setMode(BundleID, String)
    /// Go and pick the zone an app is fixed to.
    case chooseFixedZone(BundleID)
    case cancelChoosingZone
    case setEnforce(BundleID, auto: Bool)
    case removeRule(BundleID)
    case launch(BundleID)
    case relaunch(BundleID)
    case relaunchAll
    case cancelRelaunch(BundleID)
    case resume(BundleID)

    // The self-check
    case setCheckOption(CheckOption, Bool)
    case runCheck
    case copyReport
    // The environment check
    case runEnvironmentCheck
    case copyEnvironmentReport

    // Settings
    case setStartAtLogin(Bool)
    case openLoginItemsSettings
    case restoreAll
    case openURL(String)
    case copy(String)
    case quit
}

public enum SearchField: String, Equatable, Sendable {
    case zone
    case app
}

public enum CheckOption: String, Equatable, Sendable {
    /// Also test session-wide variables (sets one for a few seconds).
    case session
    /// Also start a throw-away instance of each supported browser.
    case browsers
}

/// What the app has to do outside the window model for an action.
public enum WindowEffect: Equatable, Sendable {
    /// Hand a command to the service, as the command line would, and show its answer.
    case service(CLICommand)
    case copy(String)
    /// A report: on the clipboard as transient and concealed, and taken off it again after a minute.
    case copyTransient(String)
    case openLoginItemsSettings
    case openURL(String)
    /// Show the system's panel for choosing an app.
    case pickApp
}
