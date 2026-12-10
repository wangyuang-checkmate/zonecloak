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
    /// Show the section with this `id` as a sheet over the page (`WindowSection.sheet`), or close
    /// the sheet that is showing (`nil`). Nothing leaves the window (0.4.3).
    case showSheet(String?)

    // What only an administrator may change: each becomes a request to the helper that carries an
    // administrator's approval (`WindowEffect.adminRequest`).
    case setEnabled(Bool)
    /// Put the app at this path on the protected list.
    case protect(BundleID, path: String)
    case unprotect(BundleID)
    /// Freeze the programs the app starts from elsewhere (the commands a terminal runs) with it.
    case setFreezeChildren(BundleID, Bool)
    /// Fix the system zone by hand: following the exit stops.
    case setManualZone(ZoneID)
    /// Follow the exit again: clears a zone set by hand, and "following stopped".
    case followExit
    case applyFix(FixID)
    /// Turn an opt-in fix off (0.4.4, `HelperFixes.optInFixes`): the helper puts back what it set.
    /// The other fixes are not turned off from the window.
    case unapplyFix(FixID)
    /// Pause the tunnel guard for this many minutes (0.4.6, `AdminRequest.pauseTunnelGuard`), so a
    /// network's login page can be reached; 0 ends a pause. With an administrator.
    case pauseTunnelGuard(minutes: Int)
    /// Reset the country a browser remembers (0.4.6, `AdminRequest.resetBrowserCountry`), from the
    /// Leak Test's line, while the browser is seen closed (`WindowInput03.chromeRunning`). With an
    /// administrator.
    case resetBrowserCountry(CountryResetBrowser)
    /// Saved Wi‑Fi networks (0.4.5): open the list of networks to forget (the helper lists them),
    /// tick one of the list by its place in it, and forget the ticked ones (asks first, then an
    /// administrator). A network is named by its place, never by its name, outside the list.
    case openSavedWiFi
    case pickSavedWiFi(Int, Bool)
    case forgetSavedWiFi
    /// Put every ticked app (`WindowModel.selection`) on the protected list, in one request.
    case protectPicked

    // What stays in the window
    /// Tick or untick an app that is offered for protection. Nothing is sent: `protectPicked` sends.
    case pick(BundleID, path: String, Bool)

    // What the agent does
    /// The two switches of what the agent does by itself (`AutomationSettings`).
    case setNotifications(Bool)
    case setAutoRestart(Bool)
    /// How ZoneCloak looks (0.4.4): follow the system, light or dark (`DisplaySettings`).
    case setAppearance(AppearanceChoice)
    /// Measure the exit now.
    case checkExitNow
    /// Look at launchd's job for the agent again now ("Check Again", 0.4.1): what the window says
    /// of it is measured anew, and launchd may be asked at once whatever it refused before.
    case checkAgentJob
    /// Put launchd's job for the agent back ("Restore Background Job", 0.4.2): its file as the
    /// installer writes it, loaded (`WindowEffect.restoreAgentJob`).
    case restoreAgentJob
    /// Quit these apps normally and open them again, so that they read the zone anew.
    case restartApps([BundleID])
    case runSelfTest
    case runEnvironmentCheck
    case copyEnvironmentReport
    case dismissMigrationNotes
    /// 0.4.5: turn the recommended new fixes on with one administrator (`Page.newFixesOffer`), or
    /// put the offer away ("Not Now", kept in the agent's state).
    case applyRecommendedFixes
    case declineNewFixes
    case quit
    /// Updates (0.4.0): the user's choice of the three modes; "check now"; "install". The last two
    /// ask first when the request would go out without the VPN (`WindowModel.updateGoesOffVPN`).
    case setUpdateMode(UpdateMode)
    case checkForUpdates
    case installUpdate

    // Outside the window
    /// Let the user pick an app that is not in the list.
    case pickOtherApp
    case openSettings(SettingsPane)
    /// Open an app the window found on this Mac (the VPN client, for a setting only it has).
    case openApp(path: String)
    case openURL(String)
    case copy(String)
    /// The About window (0.4.2), from the Settings page.
    case showAbout
    /// Ask a VPN with its own daemon to connect, by its catalogue id (`WindowEffect.connectClient`).
    case connectClient(String)
}

/// An app ticked for protection: what the request will name.
public struct AppPick: Equatable, Sendable {
    public var bundleID: BundleID
    public var path: String

    public init(bundleID: BundleID, path: String) {
        self.bundleID = bundleID
        self.path = path
    }
}

public enum SearchField: String, Equatable, Sendable {
    case zone
    case app
}

/// What the app has to do outside the window model for an action.
public enum WindowEffect: Equatable, Sendable {
    /// A request to the system helper that changes what is protected or what the system is made
    /// to show. Since 0.4.0 the agent sends it as `AdminSend` says: without an authorisation where
    /// it may go free (an app added, protection switched on, the chosen fixes again), and with one
    /// (an empty authorization's external form, kept until the helper answers; the helper shows
    /// the dialog) once the helper said it needs an administrator. Answered with `.done`, `.refused`,
    /// `.notAuthorized` or `.unreachable`. After `.manualZone(nil)` that is done, the agent
    /// measures the exit at once (ExitFollow `.manualCheck`): following resumes on both sides.
    case adminRequest(AdminRequest)
    /// Ask the helper for the saved Wi‑Fi networks (0.4.5, `HelperRequest.listSavedWiFi`); the
    /// answer comes back as `WindowAnswer.savedWiFi`.
    case listSavedWiFi
    /// The helper's read-only self-test (`HelperRequest.selfTest`); its result comes back in
    /// `WindowInput03.selfTest`.
    case runSelfTest
    /// The agent keeps these switches (`AgentState.automation`) and goes by them from now on.
    /// Nothing of the helper's: no administrator, and no answer to show.
    case setAutomation(AutomationSettings)
    /// The agent keeps this appearance (`AgentState.display`, 0.4.4) and the app shows itself in it
    /// from now on (`NSApp.appearance`). Nothing of the helper's: no administrator, and no answer
    /// to show.
    case setAppearance(AppearanceChoice)
    /// The agent measures the exit now (ExitFollow `.manualCheck`). Sent only while following.
    case checkExit
    /// The agent looks at launchd's job for it again now (`AgentService.checkAgentJobAgain`).
    /// Answered with `.done`.
    case checkAgentJob
    /// The agent puts launchd's job back (`AgentService.restoreAgentJob`, 0.4.2). Answered with
    /// `.jobRestore`: what became of the file once it was back, or `nil` when it was not put back
    /// (`WindowModel.restoreAnswer`).
    case restoreAgentJob
    /// Quit these apps normally and open them again (no zone is handed to them: the system zone is
    /// what they read).
    case relaunch([BundleID])
    /// The migration notes have been read: not shown again.
    case dismissMigrationNotes
    /// The offer of the new fixes is put away (0.4.5, `AgentService.declineNewFixes`): not shown again.
    case declineNewFixes
    /// Hand a command to the service, as the command line would, and show its answer.
    case service(CLICommand)
    case copy(String)
    /// A report: on the clipboard as transient and concealed, and taken off it again after a minute.
    case copyTransient(String)
    /// Only `https` addresses are opened.
    case openURL(String)
    case openSettings(SettingsPane)
    case openApp(path: String)
    /// Show the system's panel for choosing an app.
    case pickApp
    /// Bring up the About window (0.4.2). Nothing of the agent's.
    case showAbout
    /// The user's choice for updates (`UpdateCoordinator.setMode`). Answered with `.done`.
    case setUpdateMode(UpdateMode)
    /// "Check now" or "install" (`UpdateCoordinator.request`). `offTunnelConfirmed`: the user was
    /// asked and said yes to a request that goes out without the VPN. Answered with
    /// `WindowModel.updateAnswer` of what the coordinator said.
    case update(UpdateVerb, offTunnelConfirmed: Bool)
    /// Run the "connect" command of the catalogued VPN with this id, as the user: the command line
    /// is `DaemonVPNCommand.invocation(.connect, …)` and nothing else, and it is not run when that
    /// gives none. Answered with `.done` when the tool ended without an error, `.refused` otherwise.
    /// The agent reads the client again right after.
    case connectClient(clientID: String)
}
