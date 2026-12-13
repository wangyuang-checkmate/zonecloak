import Foundation

public enum Language: String, Codable, Sendable, CaseIterable {
    case zhHans
    case en

    /// Chinese when the user's first preferred language is any Chinese variant, otherwise English.
    public static func preferred(_ tags: [String]) -> Language {
        guard let first = tags.first?.lowercased() else { return .en }
        return first == "zh" || first.hasPrefix("zh-") || first.hasPrefix("zh_") ? .zhHans : .en
    }
}

/// Every user-visible string of the menu and of `zonecloak status`. Parameters are written as `{name}`.
public enum StringKey: String, CaseIterable, Sendable {
    // 0.4.6, workstream A (`StringsGuard046.swift`): the tunnel guard, Wi‑Fi off, the WebRTC policy's row.
    case fxTunnelGuard, fxWiFiOff
    case fnTunnelGuardOff, fnWiFiOffOff
    case fdTunnelGuard, fdWiFiOff
    case fhTunnelGuard, fhWiFiOff
    case fpTunnelGuard, fwTunnelNoNode, fwTunnelDNSOnPhysical, fwTunnelMainRules, fwTunnelMullvad, fwTunnelPaused, fwTunnelConfirming
    case fwTunnelProtectionOff
    case btnPauseTunnelGuard, btnResumeTunnelGuard
    case fpWiFiOff, fwWiFiNoWired, fwWiFiWiredLost, fwWiFiNone
    // 0.4.5, workstream B (`StringsLAN045.swift`): the local-network fixes and Leak Test lines.
    case fxRouterBlock, fxTimeServer, fxLeasePin
    case fdRouterBlock, fdTimeServer, fdLeasePin
    case fhRouterBlock, fhTimeServer, fhLeasePin
    case fpRouterBlock, fpLeasePin
    case fnRouterBlockOff, fnTimeServerOff, fnLeasePinOff
    case todoNewFixesTitle, todoNewFixesText, btnTurnOnNewFixes, btnNotNow
    case envDHCPRouterOnly, envDHCPDetails, envAdviceDHCPDetails, envDHCPPinned, envDHCPPinnedNetworkDNS, envAdviceDNSFollowOn
    case envWiFiHardwareAddress, envWiFiPrivateAddress, envAdviceWiFiAddress
    case envEstimatedCountrySame, envEstimatedCountryOther, envEstimatedCountryNoExit, envAdviceEstimatedCountry
    case ltEstimatedCountrySame, ltEstimatedCountryOther, ltEstimatedCountryNoExit
    case envRouterPublicAnswers, envRouterPublicBlocked, envRouterPublicQuiet, envAdviceRouterPublic
    case ltDHCPRouterOnly, ltDHCPDetails, ltDHCPPinned, ltDHCPPinnedNetworkDNS, ltWiFiHardwareAddress, ltWiFiPrivateAddress
    case ltRouterPublicAnswers, ltRouterPublicBlocked, ltRouterPublicQuiet

    case enabled
    case disabled
    case followingExit
    case fixedZone
    case zoneNotChosen

    case attentionZoneNotExit
    case attentionHomeNetwork
    case attentionNoLoginProtection
    case attentionIPv6Bypass
    case attentionWrongZoneRunning

    case stateNotRunning
    case stateActive
    case stateIneffective
    case stateNeedsRelaunch
    case stateWaitingQuit
    case stateRelaunching
    case statePaused
    case stateStale
    case stateUnmanaged

    case evidenceVerified
    case evidenceInjected
    case evidencePresumed
    case evidenceNative

    case morePending
    case externalInstances
    case keepWarmPaused

    case actionRestart
    case actionCancel
    case actionLaunch
    case actionRestartAll

    case menuZone
    case menuScope
    case menuHardening
    case menuDoctor
    case menuSettings
    case menuRestoreAll
    case menuQuit
    case noApps

    // Command-line answers.
    case cliNotManaged
    case cliNotInstalled
    case cliWrongZoneRunning
    case cliStarted
    case cliDelivered
    case cliRestarted
    case cliDidNotQuit
    case cliDidNotQuitDropped
    case cliMisdelivered
    case cliSessionHint
    case cliStartFailed
    case cliNothingToRestart
    case cliRestartingAll
    case cliNothingPending
    case cliBusy
    case cliZoneSet
    case cliZoneUnknown
    case cliRuleSet
    case cliRuleRemoved
    case cliNoSuchRule
    case cliNeedRestart
    case cliRestoreDone
    case cliRestoreConflict
    case cliRestoreFailed
    case cliStillDisguised
    case cliSystemZoneReminder
    case cliQuitting
    case cliQuitStopFailed
    case cliNotRunning
    case cliNoAnswer
    case cliCannotStart
    case cliLoginItemOn
    case cliLoginItemOff
    case cliLoginItemNeedsApproval
    case cliLoginItemFailed
    case cliCannotManageSelf
    case cliCannotManageSystem
    case cliWriteFailed
    case cliStartStalled
    case cliStartedElsewhere
    case cliAbandoned
    case cliCancelled
    case cliNothingToCancel
    case cliResumed
    case cliNotPaused
    case cliRestoreSwitchedOff
    case cliInvalidRequest
    case cliShuttingDown
    case cliDoctorUnavailable

    // Dialogs of the menu-bar app.
    case confirmRestartMessage
    case buttonCopy
    case buttonOK
    case noticeFileReset
    case noticeConfigCleaned
    case cliNotSaved
    case ruleFollow
    case ruleReal
    case enforceAuto
    case enforceAsk

    // Self-check report.
    case doctorTitle
    case doctorHost
    case doctorAboveTested
    case doctorPrivacy
    case doctorSummaryPass
    case doctorSummaryFail
    case doctorOwned
    case sipEnabled
    case sipDisabled
    case sipUnknown
    case verdictPass
    case verdictFail
    case verdictInconclusive
    case verdictSkipped
    case verdictInfo
    case checkLaunchZone
    case checkLaunchControl
    case checkWebZone
    case checkReadBack
    case checkReadBackOther
    case checkQuit
    case checkSession
    case checkBrowser
    case checkLoginItem
    case checkLocation

    // Browser hardening.
    case hardeningOff
    case hardeningSupported
    case hardeningNotControllable
    case hardeningWithheld
    case hardeningUnavailable
    case hardeningWebRTCStrict
    case hardeningWebRTCTun
    case hardeningWebRTCPartial
    case hardeningBlockLocation
    case hardeningRestart
    case firefoxPolicyTaken
    case firefoxUserPoliciesDisabled
    case firefoxPoliciesDisabled
    case policyLayerSystem
    case policyLayerManaged

    // The main window and the menus the app has while the window is open.
    case menuOpenWindow
    case appMenuHide
    case appMenuQuit
    case menuEdit
    case menuCut
    case menuCopy
    case menuPaste
    case menuSelectAll
    case menuWindow
    case menuMinimize
    case menuCloseWindow

    case wNavOverview
    case wNavApps
    case wNavZone
    case wNavCheck
    case wNavSettings
    case wSwitchOn
    case wSwitchOff
    case wReopen
    case wAddApps
    case wModeFollow
    case wModeReal
    case wModeFixed
    case wEnforceAsk
    case wEnforceAuto
    case wAddSection
    case wAppSearch
    case wOtherApp
    case wNoAppMatch
    case wMoreApps
    case wRunning
    case wZoneSearch
    case wNoZoneMatch
    case wCurrent
    case wCopyReport
    case wReportCopied
    case wAbout
    case wVersion
    case wOpenReleases
    case wQuitButton
    case wConfirmQuitTitle
    case wPendingRestart
    case wRestoreSwitchedOff
    case wWrongZoneRunning
    case wNotManaged
    case wKeptClosed
    case stateAwaitingAnswer
    case wQuitting
    case wRuleSet
    case envVerdictGood
    case envVerdictInfo
    case envVerdictAttention
    case envVerdictProblem
    case envReportTitle
    case envReportPrivacy
    case envVPNTunnel
    case envVPNProxyNotListening
    case envVPNOffline
    case envVPNNone
    case envVPNUnknown
    case envVPNProxyOnly
    case envVPNProxyRemote
    case envVPNAutomaticProxy
    case envAdviceUseTUN
    case envAdviceProxyNotListening
    case envIPv6None
    case envIPv6Tunnel
    case envIPv6Physical
    case envIPv6Unknown
    case envAdviceIPv6LinkLocal
    case envAdviceIPv6Tunnel
    case envAdviceIPv6OnlyNetwork
    case envIPv6AddressPresent
    case envIPv6AddressAbsent
    case envDNSPhysical
    case envDNSUnknown
    case envDNSBound
    case envDNSLocal
    case envDNSNoRoute
    case envDNSFakeIP
    case envDNSTunnel
    case envAdviceDNS
    case envAdviceDNSLocal
    case envZoneIsTarget
    case envZoneNotTarget
    case envZoneNoTarget
    case envZoneLinkUnusual
    case envAdviceSetSystemZone
    case envAdviceChooseZone
    case envCityNone
    case envCityOther
    case envCityUnreadable
    case envCitySame
    case envAdviceCity
    case envAdviceCityUnreadable
    case envLocationOn
    case envLocationOff
    case envLocationUnknown
    case envAdviceLocation
    case envAutomaticZoneMoot
    case envAutomaticZoneOn
    case envAutomaticZoneOff
    case envAutomaticZoneOldRecord
    case envAutomaticZoneUnknown
    case envAdviceAutomaticZone
    case envComputerNamePersonal
    case envComputerNameGeneric
    case envComputerNameUnknown
    case envAdviceComputerName
    case envSIPOn
    case envSIPOff
    case envSIPUnknown
    case wEnvSection
    case wEnvAbout
    case wEnvRun
    case wEnvRunning
    case wEnvNothingFound
    case wEnvUnavailable
    case cliEnvironmentUnavailable

    // 0.3.0: the window and the status menu of the protection (spec v2 §4).
    case hlConnectingTitle
    case hlConnectingText
    case hlOffTitle
    case hlAgentTitle
    case hlAgentText
    case hlNotInstalledTitle
    case hlNotInstalledText
    case hlNotInstalledTextNoCommand
    case hlHelperSilentTitle
    case hlHelperSilentText
    case hlSessionEndingTitle
    case hlSessionEndingText
    case hlNothingTitle
    case hlNothingText
    case hlFrozenTitle
    case hlFrozenText
    /// Paused for a reason no Issue speaks for (0.4.3): nothing listed below to point to.
    case hlFrozenSelf
    case hlThawingTitle
    case hlThawingText
    case hlProtectedTitle
    case hlProtectedText
    case kindNetwork
    case kindClient
    case kindExit
    case kindZone
    case kindSystemSetting
    case kindAgent
    case kindPower
    case rOffline
    case rNoTunnel
    case rProxyOnly
    case rProxyNotListening
    case rAutomaticProxy
    case rRouteUnknown
    case rIPv6OutsideTunnel
    case rIPv6Unknown
    case rDNSOutsideTunnel
    case rDNSUnknown
    case rClientNotGlobal
    case rClientTunOff
    case rExitUnconfirmed
    case rExitDirect
    case rExitUnstable
    case rExitStoppedFollowing
    case rZoneMismatch
    case rZoneChanging
    case rAutomaticZoneOn
    case rAutomaticZoneUnreadable
    case rLocationServicesOn
    case rLocationServicesUnreadable
    case rAgentSilent
    case rAgentNotRegistered
    case rSleeping
    case rWakeUnverified
    case todoTitle
    case adYourClient
    case adHelperTitle
    case adHelperText
    case adAgentTitle
    case adAgentText
    // 0.4.1: launchd's job for the agent, as measured (U15.1 A).
    case adJobNotRunningTitle
    case adJobNotRunningText
    case adJobMissingTitle
    case adJobMissingText
    case adJobMissingTextInstall
    case adJobMissingTextNoCommand
    case adReinstallTitle
    case adReinstallText
    case adConnectTitle
    case adConnectText
    case adDNSTitle
    case adDNSText
    case adIPv6Title
    case adIPv6Text
    case adTUNTitle
    case adTUNText
    case adTUNBesideText
    case adGlobalTitle
    case adGlobalText
    case adFakeIPTitle
    case adFakeIPText
    case adNodeTitle
    case adNodeText
    case adInstallTitle
    case adInstallText
    case adInstallTextNoCommand
    case adNotTakenTitle
    case adNotTakenText
    case adZoneGuardTitle
    case adZoneGuardText
    case adAnotherTitle
    case adAnotherText
    case adFollowTitle
    case adFollowText
    case adLocationTitle
    case adLocationText
    case adRestartTitle
    case adRestartText_one
    case adRestartText_other
    case btnOpenLoginItems
    case btnOpenLocation
    case btnOpenApp
    case btnFollowAgain
    case btnRestartApps
    case btnCheckNow
    case btnCheckAgain
    case btnRestoreAgentJob
    case btnCopyInstallCommand
    case btnApplyFix
    case btnRemoveApp
    case btnCopyCommand
    case btnOpenTerminal
    case btnOpenOverview
    case btnTurnOn
    case btnSwitchOff
    case btnSwitchOffEllipsis
    case btnSetByHand
    case exitTitle
    case exitZoneLabel
    case exitStateLabel
    case exitEvidenceLabel
    case exConfirmed
    case exManual
    case exChecking
    case exNotChecked
    /// The VPN location while connecting to the helper (0.4.3).
    case exWaitingHelper
    /// The VPN location not checked, with nothing above to wait for (0.4.3).
    case exNotYetChecked
    case exUnreachable
    case exNoAgreement
    case exMoved
    case exNotAccepted
    case exDirect
    case exUnstable
    case exStopped
    case exHelperSilent
    case evThroughNode
    case evUnverified
    case evDirect
    case clientNameLabel
    case clientInterfaceLabel
    case clientFakeIPLabel
    case clNone
    case clNotRead
    case clNoInterface
    case clLocked
    case clConflicting
    case clRead
    case clOtherClash
    case modeGlobal
    case modeGlobalDirect
    case modeRule
    case modeDirect
    case modeUnknown
    case tunOn
    case tunOff
    case tunUnsaid
    case fakeYes
    case fakeNo
    case fakeUnknown
    case fixesTitle
    case fxLocation
    case fxAutoZone
    case fxCity
    case fxIPv6
    case fxName
    case fxRegion
    case fxIpconfig
    case fsApplied
    case fsPending
    case fsCannot
    case fsNotWanted
    case fsNotNeeded
    case fdLocation
    case fdAutoZone
    case fdCity
    case fdIPv6
    case fdName
    case fdRegion
    case fdIpconfig
    case fpPending
    case fpIPv6
    case fpRegion
    case fnNotWanted
    case fnIPv6NotNeeded
    case fhLocation
    case fhAutoZone
    case fhCity
    case fhIPv6
    case fhName
    case fhRegion
    case fhIpconfig
    case chTitle
    case chWord
    case chHelperVisible
    case chLinkChangeTime
    case chPrebootStale
    case chUnifiedLog
    case chCityKeysReturned
    case chLocationStillOn
    case chWebContent
    case stTitle
    case stAbout
    case stRun
    case stRunning
    case stFailed
    case stPassed
    case stSIP
    case stZoneList
    case stResolver
    case stPreboot
    case stLocation
    case stAutoZone
    case stSigning
    case sdSIP
    case sdZoneList
    case sdResolver
    case sdPreboot
    case sdLocation
    case sdAutoZone
    case sdSigning
    case svPass
    case svAttention
    case svFail
    case svUnknown
    case appsProtectedTitle
    case appsNotYet
    case appsUnavailable
    case appsFreezeChildren
    case appsRestartStatus
    case appsFull
    case appsFootnote3
    case appsOffBanner
    case appsCannotProtect
    case appsAlreadyProtected
    case appsOtherCopyProtected
    case pageNotInstalled
    case zoneAcceptedLabel
    case zoneNoneYet
    case zoneHowLabel
    case zoneFollowing
    case zoneStopped
    case zoneManual
    case zoneUnknown
    case zoneUnavailable
    case zoneManualTitle
    case protectionTitle
    case protectionToggle
    case settingsNotYet
    case settingsUnavailable
    case regionTitle
    case regionNote
    case regionNowLabel
    case uninstallTitle
    case uninstallText
    case uninstallElsewhere
    case quitAbout
    case confirmOffTitle
    case confirmOffText
    case confirmManualTitle
    case confirmManualText
    case confirmQuitText3
    case confirmQuitNotInstalled
    case msgWaitingAdmin
    case msgNotAuthorized
    case msgRefused
    case msgRestartNotDone
    case msgUnreachable
    case msgHelperSilent
    case msgProtectedChanged
    case msgProtectionOn
    case msgProtectionOff
    case msgManualSet
    case msgFollowing
    case msgFixApplied
    case msgDone
    case msgRestartWhileFrozen
    case msgJobRestored
    case msgJobNotRestored
    case msgJobNotRestoredNoCommand
    case msgJobBackSwitchedOff
    case msgJobBackNotLoaded
    case migScope
    case migWasOff
    case migChosenZone
    case migOwnZone
    case migRealZone
    case migNotInstalled
    case migOutside
    case migVPNClient
    case migListFull
    case migUnusable
    case menuHeadConnecting
    case menuHeadOff
    case menuHeadAgent
    case menuHeadNotInstalled
    case menuHeadHelperSilent
    case menuHeadSessionEnding
    case menuHeadNothing
    case menuHeadFrozen
    case menuHeadThawing
    case menuHeadProtected
    case menuMarkFrozen

    // MARK: 0.4.0 — updates. The texts are in StringsUpdate.swift.

    case updSection
    case updAbout
    case updModeTitle
    case updModeAutomatic
    case updModeNotify
    case updModeOff
    case updCheckNow
    case updInstall
    case updStatusLabel
    case updNoRepository
    case updNever
    case updChecking
    case updUpToDate
    case updCheckFailed
    case updAvailable
    case updNeedsNewerSystem
    case updDownloading
    case updDownloadFailed
    case updWaitingQuiet
    case updInstalling
    case updInstalled
    case updFailedProvenance
    case updFailedNotApplicable
    case updFailedLocal
    case updFailedSwap
    case updFailedSwapNoCommand
    case updNoTunnelNote
    case updConfirmCheckTitle
    case updConfirmInstallTitle
    case updConfirmOffVPNText
    case updConfirmDNSOffVPNText
    case updNoDNSTunnelNote
    case updCliNeedsWindowDNS
    case updConfirmContinue
    case updCardAvailableTitle
    case updCardAvailableText
    case updCardFailedTitle
    case updNoticeAvailable
    case updNoticeFailedSwap
    case updAgoNow
    case updAgoMinutes_one
    case updAgoMinutes_other
    case updAgoHours_one
    case updAgoHours_other
    case updAgoDays_one
    case updAgoDays_other
    case updMsgBusy
    case updMsgNothingToInstall
    case updMsgRouteChanged
    case updFailedIncomplete
    case updFailedIncompleteNoCommand
    case updCliNeedsWindow
    case updCliCheckStarted
    case updCliInstallStarted
    case updCliUsage

    case updFailedSystemTooOld
    case updFailedAppManagement
    case updFailedAppManagementNoCommand
    case updFailedNotBack
    case updFailedNotBackNoCommand
    case updNoticeFailedAppManagement
    case updNoticeFailedIncomplete
    case updNoticeFailedNotBack
    case updCheckFailedNoRetry
    case updDownloadFailedManual
    case updTestTrust
    // (update keys go above this line)

    // MARK: 0.4.0 — a VPN with its own daemon (Mullvad). The texts are in StringsDaemonVPN.swift.

    case dvConnectTitle
    case dvConnectText
    case dvBtnConnect
    case dvExcludedTitle
    case dvExcludedText
    case dvDNSTitle
    case dvDNSText
    case dvIPv6Title
    case dvIPv6Text
    case dvNodeTitle
    case dvNodeText
    case dvAnotherTitle
    case dvAnotherText
    case dvNotTakenTitle
    case dvNotTakenText
    case dvRNotConnected
    case dvRChanging
    case dvRExcluded
    case dvStateLabel
    case dvStCarrying
    case dvStOtherRoute
    case dvStNoInterface
    case dvStConnecting
    case dvStDisconnecting
    case dvStDisconnected
    case dvStError
    case dvStUnreadable
    case dvDNSLabel
    case dvDNSForwarded
    case dvDNSNotConfirmed
    case dvSplitLabel
    case dvSplitNone
    case dvSplitExcluded
    case dvSplitUnverified
    case dvLockdownLabel
    case dvLockdownOn
    case dvLockdownOff
    case dvLockdownUnknown
    case dvLockdownSuggestion
    case dvEvDaemonExit
    case dvAppExcluded
    case dvAppsUnverified
    case dvMsgConnectAsked
    case dvMsgConnectFailed
    case dvDiagTitle
    case dvDiagDaemon
    case dvDiagStatus
    case dvDiagState
    case dvDiagRoute
    case dvDiagDNS
    case dvDiagExit
    case dvDiagSplit
    case dvYes
    case dvNo
    case dvUnknown
    case dvEnvTunnel
    case dvEnvConnect
    case dvEnvDNS
    case dvEnvDNSOwned
    case dvDiagSection
    case dvOpenTitle
    case dvBlockingTitle
    case dvBlockingText
    case dvStuckTitle
    case dvStuckText
    case dvRBlocking
    case dvRStuck
    // (daemon VPN keys go above this line)

    // MARK: 0.4.0 — less to do by hand. The texts are in StringsAutomation.swift.

    // Notifications (`NotificationPolicy`).
    case ntfFrozenStep
    case ntfFrozenNoStep
    case ntfFrozenByAgentBody
    case ntfRunningTitle
    case ntfRunningBody
    case ntfRestartedTitle
    case ntfRestartedBody
    case ntfAwaitRestartTitle
    case ntfAwaitRestartBody
    case ntfUpdatedTitle
    case ntfUpdatedTitleNoVersion
    case ntfUpdatedBody
    case ntfUpdateFailedTitle
    case ntfUpdateFailedBody
    case ntfAndMore
    // MARK: About ZoneCloak (0.4.2) — texts in `Strings.about`
    case abWindowTitle
    case abMenuItem
    case abAppMenuItem
    case abVersion
    case abVersionOnly
    case abTagline
    case abCopyright
    case abLicense
    case abViewLicense
    case abWebsite
    case abPrivacy
    case abCheckForUpdates
    case abPrivacyNothing
    case abPrivacyExit
    case abPrivacyDNS
    case abPrivacyUpdates
    case abPrivacyLocal
    case abLicenseMissing
    case abAcknowledgements
    case abDone
    // MARK: end of About ZoneCloak
    // The two switches on the Settings page.
    case autoNotifyToggle
    case autoRestartToggle
    // Adding several apps at once, and the first suggestions.
    case appsSuggestAbout
    case appsSuggestBrowser
    case appsSuggestChat
    case appsSuggestAssistant
    case appsPickToggle
    case btnAddOne
    case appsPickNone
    case appsPickTooMany
    case msgWorking
    // Following that resumes by itself.
    case zoneResumesBySelf
    case hlOffTextFree

    // (automation keys go above this line)

    // MARK: 0.4.2 — the redesigned window and menu. The texts are in StringsDesign.swift.

    case pillProtected
    case pillFrozen
    case pillResuming
    case pillConnecting
    case pillOff
    case pillNoApps
    case pillEnding
    case pillNotInstalled
    case pillNoHelper
    case heroZoneManual
    case adYourClientInText
    // (redesign keys go above this line)

    // MARK: 0.4.3 — the System Settings-style window and menu. The texts are in StringsRedesign.swift.
    // A key that ends in `_one` / `_other` is one of a pair for a count (`Strings.count`).

    case issueCount_one
    case issueCount_other
    case menuMoreIssues_one
    case menuMoreIssues_other
    case menuTurnOn
    case connectionTitle
    case detailsTitle
    case ovZoneLabel
    case ovZoneFollows
    case ovZoneManual
    case ovZoneStopped
    case ovZoneIDLabel
    case fixesSummary
    case hlChooseAppsTitle
    case hlHelperSilentSub
    case installCardText
    case installCardTextNoCommand
    case migBanner
    case btnReview
    case btnDone
    case whyHelperSilent
    case whyAgentLogin
    case whyJobNotRunning
    case whyAnotherNode
    case whyNotTaken
    case whyZoneGuard
    case whyDaemonConnect
    // 0.4.3, the other pages (StringsPages043.swift).
    case ltVPNTunnel
    case ltVPNProxyNotListening
    case ltVPNOffline
    case ltVPNNone
    case ltVPNUnknown
    case ltVPNProxyOnly
    case ltVPNProxyRemote
    case ltVPNAutomaticProxy
    case ltIPv6None
    case ltIPv6Tunnel
    case ltIPv6Physical
    case ltIPv6Unknown
    case ltIPv6AddressPresent
    case ltIPv6AddressAbsent
    case ltDNSBound
    case ltDNSPhysical
    case ltDNSUnknown
    case ltDNSLocal
    case ltDNSNoRoute
    case ltDNSFakeIP
    case ltDNSTunnel
    case ltZoneIsTarget
    case ltZoneNotTarget
    case ltZoneNoTarget
    case ltZoneLinkUnusual
    case ltCityNone
    case ltCityOther
    case ltCityUnreadable
    case ltCitySame
    case ltLocationOn
    case ltLocationOff
    case ltLocationUnknown
    case ltAutomaticZoneMoot
    case ltAutomaticZoneOn
    case ltAutomaticZoneOff
    case ltAutomaticZoneOldRecord
    case ltAutomaticZoneUnknown
    case ltComputerNamePersonal
    case ltComputerNameGeneric
    case ltComputerNameUnknown
    case ltSIPOn
    case ltSIPOff
    case ltSIPUnknown
    case appsStatePaused
    case appsStateNotRunning
    case appsChildrenMarker
    case appsChildrenInfo
    case appsRemoveFootnote
    case btnAddApps_one
    case btnAddApps_other
    case btnProtectApps_one
    case btnProtectApps_other
    case zoneFootnote
    case checkLastRun
    case checkCaption
    case checksPassed_one
    case checksPassed_other
    case checkIssues_one
    case checkIssues_other
    case checkWarnings_one
    case checkWarnings_other
    case checkFound
    case chCount_one
    case chCount_other
    case autoRestartCaption
    case regionCaption
    case btnUninstall
    case btnQuitEllipsis
    case confirmRestartDetail_one
    case confirmRestartDetail_other
    case abNotices
    // (0.4.3 keys go above this line)

    // 0.4.4 (StringsPlace044.swift): the appearance setting, and where the Mac really is.
    case appearanceTitle
    case appearanceSystem
    case appearanceLight
    case appearanceDark
    case wEnvPlaceSection
    case envWiFiCountryOther
    case envWiFiCountrySame
    case envWiFiCountryOff
    case envWiFiCountryNoExit
    case envAdviceWiFiCountry
    case envDeviceRegionOther
    case envDeviceRegionSame
    case envDeviceRegionNoExit
    case envAdviceDeviceRegion
    case envRouterMACReadable
    case envRouterMACHidden
    case envAdviceRouterMAC
    case envDHCPNamesNetwork
    case envDHCPClean
    case envAdviceDHCP
    case envSavedWiFiSome
    case envSavedWiFiNone
    case envAdviceSavedWiFi
    case envFindMy
    case envAdviceFindMy
    // System DNS follows the VPN (0.4.4): the row, its states, turning it on and off.
    case fxDNSFollow
    case fsDNSOff
    case fsDNSWaiting
    case fsDNSInEffect
    case fsDNSRestored
    case fnDNSFollowOff
    case fpDNSFollow
    case fdDNSFollow
    case fnDNSFollowRestored
    case fhDNSFollow
    case btnTurnOnFix
    case btnTurnOffFix
    case msgFixTurnedOff
    case chDHCPPacket
    case ltWiFiCountryOther
    case ltWiFiCountrySame
    case ltWiFiCountryOff
    case ltWiFiCountryNoExit
    case ltDeviceRegionOther
    case ltDeviceRegionSame
    case ltDeviceRegionNoExit
    case ltRouterMACReadable
    case ltRouterMACHidden
    case ltDHCPNamesNetwork
    case ltDHCPClean
    case ltSavedWiFiSome
    case ltSavedWiFiNone
    case ltFindMy
    // (0.4.4 keys go above this line)
    // 0.4.4: Check Now, visibly. The VPN location row while a check by hand runs, the window's
    // word when one cannot start, and the notification of its answer.
    case exCheckingNow
    case msgCannotCheckNow
    case ntfManualVerified
    case ntfManualNotVerified
    // 0.4.4: what each protected app's ⓘ says of the Local Network permission (U21 §2D).
    case appsLocalNetworkInfo
    // 0.4.5 (StringsWorkA045.swift): the region fix and saved Wi‑Fi networks.
    case fxDeviceRegion
    case fnDeviceRegionOff
    case fpDeviceRegion
    case fdDeviceRegion
    case fhDeviceRegion
    case fsRegionNeedsYou
    case fkNeedsApproval
    case fkNeedsRestart
    case fkPolicyForbids
    case fkNotBundled
    case fkFailed
    case fkInstalling
    case envDeviceRegionFollows
    case ltDeviceRegionFollows
    case envDeviceRegionFallback
    case ltDeviceRegionFallback
    case envSavedWiFiNames_one
    case envSavedWiFiNames_other
    case ltSavedWiFiNames_one
    case ltSavedWiFiNames_other
    case envSavedWiFiCountOnly
    case ltSavedWiFiCountOnly
    case btnForgetNetworks
    case btnForgetSelected
    case btnForget
    case wfTitle
    case wfAbout
    case wfLoading
    case wfFailed
    case wfNone
    case wfNetwork
    case wfConfirmTitle_one
    case wfConfirmTitle_other
    case wfConfirmText
    case msgForgotten
    case msgForgottenSome
    // (0.4.5 keys go above this line)
    // 0.4.6, workstream B (StringsNames046.swift): the browsers' WebRTC fix.
    case fxBrowserWebRTC
    case fnBrowserWebRTCOff
    case fdBrowserWebRTC
    case fhBrowserWebRTC
    case fpBrowserWebRTC
    // 0.4.6, workstream B (EnvironmentNames046.swift): the Leak Test's new lines, the apps' info, what can't be hidden.
    case envRADNSReadable
    case envRADNSOff
    case envAdviceRADNS
    case ltRADNSReadable
    case ltRADNSOff
    case envCaptiveProbe
    case envAdviceCaptive
    case ltCaptiveProbe
    case envNamesTelling
    case envNamesNeutral
    case envAdviceNames
    case ltNamesTelling
    case ltNamesNeutral
    case envPrintersTelling
    case envPrintersReadable
    case envAdvicePrinters
    case ltPrintersTelling
    case ltPrintersReadable
    case envUserRoots
    case envAdviceUserRoots
    case ltUserRoots
    case envBonjour
    case envAdviceBonjour
    case ltBonjour
    case appsBonjourInfo
    case envBrowserCountrySame
    case envBrowserCountryOther
    case envBrowserCountryNoExit
    case envAdviceBrowserCountry
    case ltBrowserCountrySame
    case ltBrowserCountryOther
    case ltBrowserCountryNoExit
    case chCaptiveProbe
    case chWiFiCountry
    case chSystemTraits
    // (0.4.6 workstream B keys go above this line)
    // 0.4.6, the macOS layer's window work (WindowBrowser046.swift): Chrome's country reset.
    case btnResetChromeCountry
    case envChromeQuitFirst
}

public enum Strings {
    /// The text for a key, with `{name}` placeholders replaced.
    public static func text(_ key: StringKey, _ language: Language, _ parameters: [String: String] = [:]) -> String {
        var out = template(key, language)
        for (name, value) in parameters {
            out = out.replacingOccurrences(of: "{\(name)}", with: value)
        }
        return out
    }

    /// The placeholders a template uses, for the test that keeps both languages in step.
    static func parameters(of template: String) -> Set<String> {
        var names: Set<String> = []
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            names.insert(String(rest[rest.index(after: open)..<close]))
            rest = rest[rest.index(after: close)...]
        }
        return names
    }

    static func template(_ key: StringKey, _ language: Language) -> String {
        let pair = about(key) ?? names046(key) ?? browser046(key) ?? lan045(key) ?? guard046(key) ?? table(key)
        return language == .zhHans ? pair.zh : pair.en
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func table(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .enabled: return ("已启用", "On")
        case .disabled: return ("已停用", "Off")
        case .followingExit: return ("跟随出口", "follows the exit")
        case .fixedZone: return ("手动", "manual")
        case .zoneNotChosen: return ("尚未选择时区（跟随系统）", "no zone chosen yet (the system's)")

        case .attentionZoneNotExit: return ("时区 ≠ 出口", "zone ≠ exit")
        case .attentionHomeNetwork: return ("本地网络", "home network")
        case .attentionNoLoginProtection: return ("开机后不会自动保护", "not protected after login")
        case .attentionIPv6Bypass: return ("IPv6 绕过了 VPN", "IPv6 bypasses the VPN")
        case .attentionWrongZoneRunning: return ("有应用带着错误的时区在运行", "an app is running in the wrong zone")

        case .stateNotRunning: return ("未运行", "not running")
        case .stateActive: return ("已生效", "active")
        case .stateIneffective: return ("未生效", "not effective")
        case .stateNeedsRelaunch: return ("待重启", "needs restart")
        case .stateWaitingQuit: return ("等待退出，退出后自动重开", "waiting for you to quit it; reopens by itself")
        case .stateRelaunching: return ("正在重启", "restarting")
        case .statePaused: return ("已暂停", "paused")
        case .stateStale: return ("仍带旧时区", "still has the old zone")
        case .stateUnmanaged: return ("未管理", "not managed")

        case .evidenceVerified: return ("已验证", "verified")
        case .evidenceInjected: return ("已注入", "injected")
        case .evidencePresumed: return ("推定", "presumed")
        case .evidenceNative: return ("无需注入", "nothing to inject")

        case .morePending: return ("另有 {count} 个实例待处理", "{count} more instance(s) need a restart")
        case .externalInstances: return ("外部实例 {count} 个", "external instances: {count}")
        case .keepWarmPaused: return ("保温已暂停", "keep-warm paused")

        case .actionRestart: return ("重新打开", "Restart")
        case .actionCancel: return ("取消", "Cancel")
        case .actionLaunch: return ("以该时区启动", "Start with this zone")
        case .actionRestartAll: return ("重启全部待处理 ({count})", "Restart all that need it ({count})")

        case .menuZone: return ("时区", "Time Zone")
        case .menuScope: return ("范围", "Scope")
        case .menuHardening: return ("浏览器加固", "Browser Hardening")
        case .menuDoctor: return ("自检…", "Self-Check…")
        case .menuSettings: return ("设置…", "Settings…")
        case .menuRestoreAll: return ("全部还原", "Restore Everything")
        case .menuQuit: return ("退出", "Quit")
        case .noApps: return ("还没有选择应用", "No apps selected yet")
        default: return more(key)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func more(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .cliNotManaged:
            return ("{app} 没有规则。先运行：zonecloak rule set {app}", "{app} has no rule. Run first: zonecloak rule set {app}")
        case .cliNotInstalled: return ("找不到应用 {app}", "app {app} was not found")
        case .cliWrongZoneRunning:
            return ("{app} 正以其他时区运行，没有交给它任何东西。加 --restart 让它先重启。",
                    "{app} is running in a different zone; nothing was handed to it. Add --restart to restart it first.")
        case .cliStarted: return ("已启动 {app}（{zone}）", "started {app} ({zone})")
        case .cliDelivered: return ("已交给 {app}（{zone}）", "handed to {app} ({zone})")
        case .cliRestarted: return ("已重启 {app}（{zone}）", "restarted {app} ({zone})")
        case .cliDidNotQuit:
            return ("{app} 在 {seconds} 秒内没有退出。它退出后会自动重开。",
                    "{app} did not quit within {seconds} s. It reopens by itself once it quits.")
        case .cliDidNotQuitDropped:
            return ("{app} 在 {seconds} 秒内没有退出。它退出后会自动重开；这次给的地址已丢弃。",
                    "{app} did not quit within {seconds} s. It reopens by itself once it quits; the addresses given now were dropped.")
        case .cliMisdelivered:
            return ("系统把这次打开交给了 {app} 的另一个实例：它不是 ZoneCloak 启动的，时区与 {zone} 不同。",
                    "the system handed this to another instance of {app}: one ZoneCloak did not start, running in a zone other than {zone}.")
        case .cliSessionHint:
            return ("它的窗口不会自动恢复（默认设置下如此）；可以在它的“历史记录”菜单里恢复上次的会话。",
                    "Its windows do not come back by themselves (with default settings); its History menu can restore the last session.")
        case .cliStartFailed: return ("{app} 没有启动成功", "{app} did not start")
        case .cliNothingToRestart: return ("{app} 不需要重启", "{app} does not need a restart")
        case .cliRestartingAll: return ("正在重启：{apps}", "restarting: {apps}")
        case .cliNothingPending: return ("没有待重启的应用", "no app needs a restart")
        case .cliBusy: return ("{app} 还在处理上一个请求，请稍后再试", "{app} is busy with an earlier request; try again shortly")
        case .cliZoneSet: return ("时区已设为 {zone}", "zone set to {zone}")
        case .cliZoneUnknown: return ("这台 Mac 不认识时区 {zone}", "this Mac does not know the zone {zone}")
        case .cliRuleSet: return ("规则：{app} → {mode}（{enforce}）", "rule: {app} → {mode} ({enforce})")
        case .cliRuleRemoved: return ("已移除规则：{app}", "rule removed: {app}")
        case .cliNoSuchRule: return ("{app} 没有规则", "{app} has no rule")
        case .cliNeedRestart:
            return ("{count} 个应用待重启：zonecloak relaunch --all", "{count} app(s) need a restart: zonecloak relaunch --all")
        case .cliRestoreDone: return ("已还原的改动：{count} 处", "changes undone: {count}")
        case .cliRestoreConflict: return ("未还原（之后被其他程序修改过）：{target}", "not undone, changed by something else since: {target}")
        case .cliRestoreFailed: return ("无法还原：{target}", "couldn't undo: {target}")
        case .cliStillDisguised:
            return ("仍带着伪装时区在运行，退出后恢复：{apps}", "still running with the disguised zone until they are quit: {apps}")
        case .cliSystemZoneReminder:
            return ("系统时区仍是 {zone}，原来是 {home}，请到系统设置里改回。",
                    "The system time zone is still {zone}; it was {home}. Change it back in System Settings.")
        case .cliQuitting: return ("正在退出", "quitting")
        case .cliQuitStopFailed: return ("保护已关闭，但本次登录的后台代理未能停止。ZoneCloak 仍在运行；请从菜单栏再次退出。", "Protection is off, but the background agent could not be stopped for this login. ZoneCloak is still running; try Quit from the menu bar again.")
        case .cliNotRunning: return ("ZoneCloak 未在运行", "ZoneCloak isn't running")
        case .cliNoAnswer: return ("ZoneCloak 无响应", "ZoneCloak isn't responding")
        case .cliCannotStart: return ("无法启动 ZoneCloak", "ZoneCloak couldn't be started")
        case .cliLoginItemOn: return ("登录时启动：已开启", "start at login: on")
        case .cliLoginItemOff: return ("登录时启动：已关闭", "start at login: off")
        case .cliLoginItemNeedsApproval:
            return ("登录项已登记，但需要你在 系统设置 → 通用 → 登录项 里允许", "registered, but it needs your approval in System Settings → General → Login Items")
        case .cliLoginItemFailed: return ("登录项设置失败：{reason}", "the login item could not be changed: {reason}")
        case .cliCannotManageSelf: return ("不能给 ZoneCloak 自己设规则", "ZoneCloak cannot manage itself")
        case .cliCannotManageSystem: return ("{app} 是系统组件，不能设规则", "{app} is part of the system and cannot be managed")
        case .cliWriteFailed: return ("设置未能存储", "the settings couldn't be saved")
        case .cliStartStalled:
            return ("{app} 在 {seconds} 秒内没有启动完成，可能有系统对话框在等你回答",
                    "{app} has not finished starting after {seconds} s; a system dialog may be waiting for an answer")
        case .cliStartedElsewhere:
            return ("{app} 已被别处重新启动，这次没有交给它任何东西", "{app} was started by something else meanwhile; nothing was handed to it")
        case .cliAbandoned: return ("{app} 的重启已作废", "the restart of {app} was abandoned")
        case .cliCancelled: return ("已取消：{app} 退出后不会被重开", "cancelled: {app} will not be reopened when it quits")
        case .cliNothingToCancel: return ("{app} 没有可取消的重启", "nothing to cancel for {app}")
        case .cliResumed: return ("已恢复 {app} 的自动修复", "automatic repair is allowed again for {app}")
        case .cliNotPaused: return ("{app} 没有被暂停", "{app} is not paused")
        case .cliRestoreSwitchedOff: return ("总开关已关闭。需要时请运行 zonecloak enable", "The master switch is now off. To use it again, run zonecloak enable.")
        case .cliInvalidRequest: return ("请求无效：{reason}", "the request isn't valid: {reason}")
        case .cliShuttingDown: return ("ZoneCloak 正在退出，请求未执行", "ZoneCloak is quitting, so the request wasn't carried out")
        case .cliDoctorUnavailable: return ("自检现在无法运行", "the self-check cannot run right now")
        case .confirmRestartMessage: return ("重新打开 {apps}？", "Restart {apps}?")
        case .buttonCopy: return ("拷贝", "Copy")
        case .buttonOK: return ("好", "OK")
        case .noticeFileReset: return ("无法读取 {file}，已另存一份并重置", "{file} couldn't be read, so it was set aside and reset")
        case .noticeConfigCleaned:
            return ("config.json 里有用不了的内容，已略去：{entries}（原文件另存在旁边）",
                    "config.json held entries that cannot be used; they were left out: {entries} (the file as it was is kept next to it)")
        case .cliNotSaved:
            return ("没能保存，{app} 没有被重启", "{app} was not restarted: its restart could not be saved first")
        case .ruleFollow: return ("跟随", "follow")
        case .ruleReal: return ("保持真实时区", "real zone")
        case .enforceAuto: return ("自动修复", "auto")
        case .enforceAsk: return ("只提示", "ask")

        case .doctorTitle: return ("ZoneCloak {version} 自检报告", "ZoneCloak {version} self-check")
        case .doctorHost: return ("macOS {os} ({build}) · {arch} · SIP {sip}", "macOS {os} ({build}) · {arch} · SIP {sip}")
        case .doctorAboveTested:
            return ("此系统版本高于 CI 实测过的最高版本 {tested}：下面是这个版本上仅有的实测结果。",
                    "This OS version is above {tested}, the highest one CI has tested: the results below are the only measurements for it.")
        case .doctorPrivacy:
            return ("本报告不含 IP、用户名和路径；时区只写成 target（目标）/ real（真实）/ other（其他）。",
                    "This report contains no IP address, user name or path; zones appear only as target / real / other.")
        case .doctorSummaryPass: return ("结论：核心机制在这台 Mac 上有效。", "Result: the core mechanism works on this Mac.")
        case .doctorSummaryFail: return ("结论：有检查没有通过，见上。", "Result: some checks did not pass, see above.")
        case .doctorOwned: return ("本工具当前写入的外部设置：{targets}", "External settings currently written by this tool: {targets}")
        case .sipEnabled: return ("开启", "on")
        case .sipDisabled: return ("关闭", "off")
        case .sipUnknown: return ("未知", "unknown")
        case .verdictPass: return ("通过", "PASS")
        case .verdictFail: return ("失败", "FAIL")
        case .verdictInconclusive: return ("无法判定", "INCONCLUSIVE")
        case .verdictSkipped: return ("跳过", "SKIPPED")
        case .verdictInfo: return ("信息", "INFO")
        case .checkLaunchZone: return ("带时区启动：libc 与 Foundation 读到目标时区", "zone given at launch reaches libc and Foundation")
        case .checkLaunchControl: return ("对照：不带时区启动时读到真实时区", "control: without a zone the real zone is read")
        case .checkWebZone: return ("网页进程（WKWebView）跟随启动时区", "web content process (WKWebView) follows the zone given at launch")
        case .checkReadBack: return ("能读回本工具所启动进程的环境", "the environment of a process the tool started can be read back")
        case .checkReadBackOther: return ("能读回其他应用（访达）的环境", "the environment of another app (Finder) can be read back")
        case .checkQuit: return ("优雅退出：请求被接受，进程随后退出", "graceful quit: accepted, and the process exits")
        case .checkSession: return ("会话变量：被继承、显式值优先、可撤销", "session variables: inherited, an explicit value wins, revocable")
        case .checkBrowser: return ("{subject}：验证页的每个通道都是目标时区", "{subject}: every channel of the verify page shows the target zone")
        case .checkLoginItem: return ("登录项", "login item")
        case .checkLocation: return ("安装位置", "install location")
        default: return hardening(key)
        }
    }

    private static func hardening(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .hardeningOff: return ("未开启", "off")
        case .hardeningSupported: return ("支持", "supported")
        case .hardeningNotControllable: return ("WebRTC 不可控", "WebRTC cannot be controlled here")
        case .hardeningWithheld: return ("未提供（测试未通过）", "not offered (it did not pass testing)")
        case .hardeningUnavailable: return ("此 Mac 上不可用：{reason}", "not available on this Mac: {reason}")
        case .hardeningWebRTCStrict: return ("WebRTC 严格", "WebRTC strict")
        case .hardeningWebRTCTun: return ("WebRTC（TUN / 系统级 VPN）", "WebRTC (TUN / system VPN)")
        case .hardeningWebRTCPartial: return ("WebRTC（仅部分键）", "WebRTC (some keys only)")
        case .hardeningBlockLocation: return ("阻断定位", "location block")
        case .hardeningRestart: return ("重启后生效：{apps}", "takes effect after a restart: {apps}")
        case .firefoxPolicyTaken:
            return ("{layer}已有 {policy} 策略，用户级的同名策略会被整条丢弃",
                    "the {layer} level already has a {policy} policy, so Firefox would discard the user-level one as a whole")
        case .firefoxUserPoliciesDisabled:
            return ("{layer}设置了 DisableMacOSUserPolicies", "DisableMacOSUserPolicies is set at the {layer} level")
        case .firefoxPoliciesDisabled:
            return ("系统级的 EnterprisePoliciesEnabled 不是 true", "EnterprisePoliciesEnabled at the system level is not true")
        case .policyLayerSystem: return ("系统级", "system")
        case .policyLayerManaged: return ("受管级", "managed")
        default: return window(key)
        }
    }

    private static func window(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .menuOpenWindow: return ("打开 ZoneCloak", "Open ZoneCloak")
        case .appMenuHide: return ("隐藏 ZoneCloak", "Hide ZoneCloak")
        case .appMenuQuit: return ("退出 ZoneCloak", "Quit ZoneCloak")
        case .menuEdit: return ("编辑", "Edit")
        case .menuCut: return ("剪切", "Cut")
        case .menuCopy: return ("拷贝", "Copy")
        case .menuPaste: return ("粘贴", "Paste")
        case .menuSelectAll: return ("全选", "Select All")
        case .menuWindow: return ("窗口", "Window")
        case .menuMinimize: return ("最小化", "Minimize")
        case .menuCloseWindow: return ("关闭窗口", "Close Window")
        default: return pages(key)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func pages(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .wNavOverview: return ("概览", "Overview")
        case .wNavApps: return ("App", "Apps")
        case .wNavZone: return ("时区", "Time Zone")
        case .wNavCheck: return ("隐私检查", "Privacy Check")
        case .wNavSettings: return ("设置", "Settings")
        case .wSwitchOn: return ("保护已开启", "Protection is on")
        case .wSwitchOff: return ("保护已关闭", "Protection is off")
        case .wReopen: return ("重开", "Reopen")
        case .wAddApps: return ("添加 App…", "Add Apps…")
        case .wModeFollow: return ("跟随目标时区（{zone}）", "Follow the target zone ({zone})")
        case .wModeReal: return ("保持真实时区（{zone}）", "Keep the real zone ({zone})")
        case .wModeFixed: return ("固定：{zone}", "Always {zone}")
        case .wEnforceAsk: return ("只提示", "Only say so")
        case .wEnforceAuto: return ("自动重启一次", "Restart it once")
        case .wAddSection: return ("添加 App", "Add Apps")
        case .wAppSearch: return ("搜索", "Search")
        case .wOtherApp: return ("选择其他 App…", "Choose Other App…")
        case .wNoAppMatch: return ("没有匹配的 App。要从其他位置选择，请点按“选择其他 App”。", "No matching apps. To pick one from another folder, click Choose Other App.")
        case .wMoreApps: return ("另有 {count} 个未显示，输入名称即可查找。", "{count} more not shown. Type a name to search.")
        case .wRunning: return ("运行中", "Running")
        case .wZoneSearch: return ("搜索城市或时区", "Search")
        case .wNoZoneMatch:
            return ("没有找到“{query}”。请尝试城市的英文名称，或 Asia/Tokyo 这样的时区 ID。",
                    "No results for “{query}”. Try a city name in English or a time zone ID, such as Asia/Tokyo.")
        case .wCurrent: return ("当前", "Current")
        case .wCopyReport: return ("拷贝报告", "Copy Report")
        case .wReportCopied: return ("报告已拷贝。剪贴板将在 60 秒后清空。", "Report copied. The clipboard is cleared after 60 seconds.")
        case .wAbout: return ("关于", "About ZoneCloak")
        case .wVersion: return ("版本", "Version")
        case .wOpenReleases: return ("查看发布页", "View Releases")
        case .wQuitButton: return ("退出 ZoneCloak", "Quit ZoneCloak")
        case .wConfirmQuitTitle: return ("退出 ZoneCloak？", "Quit ZoneCloak?")
        case .wPendingRestart: return ("{count} 个应用待重启，见“概览”。", "{count} app(s) need a restart; see Overview.")
        case .wRestoreSwitchedOff: return ("保护已关闭；需要时在“概览”里重新打开。", "Protection is now off; switch it on again in Overview when you want it.")
        case .wWrongZoneRunning: return ("{app} 正带着别的时区运行，没有交给它任何东西。先重启它。", "{app} is running in a different zone; nothing was handed to it. Restart it first.")
        case .wNotManaged: return ("{app} 没有规则。先在“应用”里添加它。", "{app} has no rule. Add it under Apps first.")
        case .wKeptClosed: return ("{app} 保持关闭，ZoneCloak 不会重开它。", "{app} stays closed; ZoneCloak will not reopen it.")
        case .stateAwaitingAnswer: return ("已被退出，等你决定是否重开", "was quit; waiting for you to say whether to reopen it")
        case .wQuitting: return ("正在退出 ZoneCloak…", "Quitting ZoneCloak…")
        case .wRuleSet: return ("{app}：{mode}；在 ZoneCloak 之外启动时：{enforce}", "{app}: {mode}; when started outside ZoneCloak: {enforce}")
        default: return environment(key)
        }
    }

    /// The environment check. Its lines say what is the case and what to do, never a zone name,
    /// a city, a computer name or an address: the report is made to be pasted elsewhere.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func environment(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .envVerdictGood: return ("正常", "Passed")
        case .envVerdictInfo: return ("提示", "Info")
        case .envVerdictAttention: return ("留意", "Warning")
        case .envVerdictProblem: return ("问题", "Issue")
        case .envReportTitle: return ("ZoneCloak {version} 泄漏检测 · macOS {os}", "ZoneCloak {version} leak test · macOS {os}")
        case .envReportPrivacy:
            return ("报告只含结论，不含时区名、城市、电脑名称或任何地址。",
                    "The report holds conclusions only. It has no time zone names, cities, computer names or addresses.")

        case .envVPNTunnel:
            return ("VPN：流量经由隧道网卡连接互联网。客户端规则让哪些连接直连，ZoneCloak 无从得知，需要保护时请使用全局模式。",
                    "VPN: Traffic to the internet goes through a tunnel. ZoneCloak can't see which connections your client's rules send direct, so use global mode when it matters.")
        case .envVPNProxyNotListening:
            return ("VPN：系统代理指向这台 Mac 上的一个端口，但没有程序在该端口监听，代理客户端可能已退出。使用系统代理的 App 无法联网，其余 App 直接使用真实网络。",
                    "VPN: The system proxy points to a port on your Mac where nothing is listening. The proxy client may have quit. Apps that use the proxy can't connect, and the rest use your real network.")
        case .envVPNOffline: return ("网络：没有通往互联网的路由（未联网）。", "Network: There's no route to the internet. Your Mac is offline.")
        case .envVPNNone:
            return ("VPN：流量经由无线局域网或以太网连接互联网，也没有设置系统代理，所有 App 都直接使用真实网络。如果是路由器在代理这台 Mac，这里无法看出。",
                    "VPN: Traffic to the internet goes through Wi‑Fi or Ethernet, and no system proxy is set. Every app uses your real network. A router that proxies for your Mac can't be seen from here.")
        case .envVPNUnknown:
            return ("VPN：无法判断流量经由哪个网络接口连接互联网，也没有设置系统代理。",
                    "VPN: ZoneCloak can't tell which network interface carries your traffic, and no system proxy is set.")
        case .envVPNProxyOnly:
            return ("VPN：只设置了系统代理，流量不经过隧道网卡。不使用系统代理的 App（多数命令行工具、部分原生 App 和所有 UDP 流量）直接使用真实网络。",
                    "VPN: Only the system proxy is set, and traffic doesn't go through a tunnel. Apps that ignore the proxy use your real network. These include most command-line tools, some native apps and all UDP traffic.")
        case .envVPNProxyRemote:
            return ("VPN：系统代理指向另一台设备，流量不经过隧道网卡。不使用系统代理的 App 直接使用真实网络。",
                    "VPN: The system proxy points to another computer, and traffic doesn't go through a tunnel. Apps that ignore the proxy use your real network.")
        case .envVPNAutomaticProxy:
            return ("VPN：系统代理为自动配置，由配置逐个决定哪些连接经过代理。流量不经过隧道网卡。",
                    "VPN: The system proxy is set up automatically, and its configuration decides which connections use it. Traffic doesn't go through a tunnel.")
        case .envAdviceUseTUN:
            return ("在客户端中打开 TUN 模式（虚拟网卡），让所有 App 的流量都经过 VPN。",
                    "Turn on TUN mode in your VPN client so every app's traffic goes through the VPN.")
        case .envAdviceProxyNotListening: return ("打开 VPN 客户端，或在“系统设置”中关闭代理。", "Open your VPN client, or turn off the proxy in System Settings.")

        case .envIPv6None:
            return ("IPv6：没有通往互联网的 IPv6 路由，不会有 IPv6 流量绕过 VPN。",
                    "IPv6: There's no IPv6 route to the internet, so no IPv6 traffic can bypass the VPN.")
        case .envIPv6Tunnel: return ("IPv6：IPv6 流量同样经由隧道网卡连接互联网。", "IPv6: IPv6 traffic to the internet goes through the tunnel too.")
        case .envIPv6Physical:
            return ("IPv6：IPv6 流量经由无线局域网或以太网连接互联网，绕过了 VPN。通过 IPv6 访问的网站和 App 能看到你的真实地址。",
                    "IPv6: IPv6 traffic goes through Wi‑Fi or Ethernet and bypasses the VPN. Sites and apps you reach over IPv6 see your real address.")
        case .envIPv6Unknown: return ("IPv6：无法判断 IPv6 流量经由哪个网络接口。", "IPv6: ZoneCloak can't tell which network interface carries IPv6 traffic.")
        case .envAdviceIPv6LinkLocal:
            return ("将“配置 IPv6”设为“仅本地链接”。\n前往“系统设置”>“网络”>“无线局域网”（或“以太网”）>“详细信息”>“TCP/IP”",
                    "Set Configure IPv6 to Link-Local Only.\nSystem Settings > Network > Wi‑Fi > Details > TCP/IP")
        case .envAdviceIPv6Tunnel:
            return ("此网络只有 IPv6，关闭 IPv6 会断网。请在客户端中打开 IPv6，让 IPv6 流量也经过 VPN。",
                    "This network has only IPv6, so turning it off would disconnect your Mac. Turn on IPv6 in your VPN client so IPv6 traffic goes through the VPN too.")
        case .envAdviceIPv6OnlyNetwork:
            return ("此网络只有 IPv6，无法去掉这个地址。要隐藏它，请换用有 IPv4 的网络，或让路由器为这台 Mac 连接 VPN。",
                    "This network has only IPv6, so the address can't be removed. To hide it, use a network with IPv4, or connect your Mac through a router that runs the VPN.")
        case .envIPv6AddressPresent:
            return ("IPv6 地址：无线局域网或以太网等非隧道网卡上有运营商分配的公网 IPv6 地址。任何 App 无需联网就能读取它，并由此得知你的运营商和所在国家或地区。",
                    "IPv6 address: Wi‑Fi, Ethernet or another interface outside the tunnel has a public IPv6 address from your provider. Any app can read it without going online. It reveals your provider and country.")
        case .envIPv6AddressAbsent: return ("IPv6 地址：隧道以外的网卡上都没有公网 IPv6 地址。", "IPv6 address: No interface outside the tunnel has a public IPv6 address.")

        case .envDNSPhysical:
            return ("DNS：至少有一个 DNS 服务器经由无线局域网或以太网访问，绕过了 VPN。它（通常是运营商或路由器）能看到你查询的域名，网页上的 DNS 泄漏测试也能看到它。",
                    "DNS: At least one DNS server is reached through Wi‑Fi or Ethernet, outside the VPN. That server, usually your provider or router, sees the sites you look up. A DNS leak test on the web sees it too.")
        case .envDNSBound:
            return ("DNS：DNS 服务器由网络自动分配，系统把对它们的查询绑定在无线局域网或以太网上，查询绕过了 VPN。运营商或路由器能看到你查询的域名，网页上的 DNS 泄漏测试也能看到它们。",
                    "DNS: The network assigned the DNS servers, and macOS sends lookups to them over Wi‑Fi or Ethernet, outside the VPN. Your provider or router sees the sites you look up. A DNS leak test on the web sees them too.")
        case .envDNSUnknown:
            return ("DNS：无法读取系统的 DNS 服务器，或无法判断它们经由哪个网络接口。",
                    "DNS: ZoneCloak couldn't read your DNS servers, or can't tell which network interface reaches them.")
        case .envDNSLocal:
            return ("DNS：系统的 DNS 查询由这台 Mac 上的一个程序处理（很可能是 VPN 客户端）。它是什么程序、再向哪里查询，这里无法看出。",
                    "DNS: A program on your Mac, most likely your VPN client, answers DNS lookups. ZoneCloak can't see which program it is or where it sends lookups next.")
        case .envDNSNoRoute: return ("DNS：没有通往 DNS 服务器的路由。", "DNS: There's no route to the DNS servers.")
        case .envDNSFakeIP:
            return ("DNS：系统的 DNS 服务器是隧道内由 VPN 客户端响应的地址。客户端本身向上游查询时是否经过代理，这里无法看出。",
                    "DNS: Your DNS server is an address inside the tunnel that your VPN client answers. ZoneCloak can't see whether the client's own lookups go through the proxy.")
        case .envDNSTunnel:
            return ("DNS：系统的 DNS 服务器经由隧道访问。VPN 客户端本身向上游查询时是否经过代理，这里无法看出。",
                    "DNS: Your DNS servers are reached through the tunnel. ZoneCloak can't see whether your VPN client's own lookups go through the proxy.")
        case .envAdviceDNS:
            return ("手动填写一个经由隧道访问的 DNS 服务器（例如 VPN 客户端提供的地址），或在客户端中打开设置系统 DNS 的选项。网络自动分配的 DNS 会被绑定在无线局域网上，手动填写的不会。\n前往“系统设置”>“网络”>“无线局域网”（或“以太网”）>“详细信息”>“DNS”",
                    "Enter a DNS server that the tunnel carries, such as the one your VPN client offers, or turn on the client's option that sets the system DNS. macOS keeps DNS servers assigned by the network on Wi‑Fi, but not ones you enter.\nSystem Settings > Network > Wi‑Fi > Details > DNS")
        case .envAdviceDNSLocal:
            return ("在客户端中将 DNS 模式设为 Fake-IP，域名会在 VPN 内解析，ZoneCloak 也认可这种方式。否则，请把系统 DNS 改为手动填写的公共 DNS 服务器，由客户端的 TUN 模式将其接入 VPN。",
                    "Set your client's DNS mode to Fake-IP. Names are then resolved inside the VPN, which ZoneCloak accepts. Otherwise, enter a public DNS server manually, and your client's TUN mode takes it into the VPN.")

        case .envZoneIsTarget:
            return ("系统时区：与 ZoneCloak 为 VPN 出口设定的时区一致，所有 App 看到的都是这个时区。",
                    "Time zone: It's the time zone ZoneCloak set for your VPN location, and every app sees it.")
        case .envZoneNotTarget:
            return ("系统时区：与 ZoneCloak 为 VPN 出口设定的时区不一致，而所有 App 看到的都是系统时区。",
                    "Time zone: It isn't the time zone ZoneCloak set for your VPN location, and every app sees it.")
        case .envZoneNoTarget:
            return ("系统时区：ZoneCloak 尚未为 VPN 出口设定时区，无从比较。",
                    "Time zone: ZoneCloak hasn't set a time zone for your VPN location yet, so there's nothing to compare.")
        case .envZoneLinkUnusual:
            return ("系统时区：/etc/localtime 不是指向时区数据库的标准链接，无法读取系统时区。",
                    "Time zone: /etc/localtime isn't the standard link into the time zone database, so the time zone can't be read.")
        case .envAdviceSetSystemZone:
            return ("ZoneCloak 的助手会把系统时区设为 VPN 出口的时区，被其他程序改掉时会再改回来。如果这一项一直存在，“概览”会说明原因。",
                    "ZoneCloak Helper sets the time zone to match your VPN location, and sets it again if something changes it. If this stays, Overview shows what's holding it up.")
        case .envAdviceChooseZone:
            return ("VPN 出口确认后，ZoneCloak 的助手会把系统时区设为出口所在的时区。“概览”会说明还在等待什么。",
                    "Once your VPN location is verified, ZoneCloak Helper sets the time zone to match it. Overview shows what it's waiting for.")

        case .envCityNone:
            return ("所选城市：系统偏好设置中常用的位置都没有存储城市（较新的系统可能存在别处）。",
                    "Selected city: No city is stored where macOS usually keeps it. Newer versions of macOS may keep it elsewhere.")
        case .envCityOther:
            return ("所选城市：系统存储的城市不在 App 应看到的时区内。App 无需任何授权就能读取这个城市及其经纬度。",
                    "Selected city: The city macOS stored isn't in the time zone apps should see. Apps can read the city and its coordinates without asking.")
        case .envCityUnreadable:
            return ("所选城市：系统存储了城市，但无法判断它属于哪个时区。App 无需任何授权就能读取它。",
                    "Selected city: macOS stored a city, but ZoneCloak can't tell its time zone. Apps can read it without asking.")
        case .envCitySame: return ("所选城市：系统存储的城市在 App 应看到的时区内。", "Selected city: The city macOS stored is in the time zone apps should see.")
        case .envAdviceCity:
            return ("ZoneCloak 的助手会删除系统存储的城市（“概览”中的隐私加固之一）。如果之后仍有这一项，请关闭“自动设定时区”，在“最近的城市”中选择 VPN 出口所在地的城市，然后再检查一次。\n前往“系统设置”>“通用”>“日期与时间”",
                    "ZoneCloak Helper removes the stored city, one of the Privacy Fixes on Overview. If this stays after that, turn off Set time zone automatically, choose a city in your VPN location as Closest City, then check again.\nSystem Settings > General > Date & Time")

        case .envAdviceCityUnreadable:
            return ("请确认“最近的城市”是 VPN 出口所在地的城市。较新的系统以地图编号存储城市，这里无法读取，所以改完后这一项也不会变为“正常”。\n前往“系统设置”>“通用”>“日期与时间”",
                    "Make sure Closest City is a city in your VPN location. Newer versions of macOS store the city as a map ID that can't be read here, so this line won't change.\nSystem Settings > General > Date & Time")
        case .envLocationOn:
            return ("定位服务：已打开。获得授权的 App 能得知这台 Mac 的真实位置，与 VPN 无关。",
                    "Location Services: On. Apps you've allowed can learn your Mac's real location, whatever the VPN does.")
        case .envLocationOff: return ("定位服务：已关闭。", "Location Services: Off.")
        case .envLocationUnknown: return ("定位服务：无法读取其状态。", "Location Services: Its state couldn't be read.")
        case .envAdviceLocation:
            return ("关闭最上方的开关。关闭后，“查找”将无法定位这台 Mac。\n前往“系统设置”>“隐私与安全性”>“定位服务”",
                    "Turn off the switch at the top. Find My won't be able to locate your Mac.\nSystem Settings > Privacy & Security > Location Services")

        case .envAutomaticZoneMoot: return ("自动设定时区：定位服务已关闭，它无法更改时区。", "Automatic time zone: With Location Services off, it can't change the time zone.")
        case .envAutomaticZoneOn: return ("自动设定时区：已打开。系统会按真实位置改回时区。", "Automatic time zone: On. macOS sets the time zone back to your real location.")
        case .envAutomaticZoneOff: return ("自动设定时区：已关闭。", "Automatic time zone: Off.")
        case .envAutomaticZoneOldRecord:
            return ("自动设定时区：普通程序无法读取当前设置，只能读到一份旧记录，它不一定与实际设置一致。",
                    "Automatic time zone: Ordinary programs can't read the current setting. Only an old record can be read, and it may not match.")
        case .envAutomaticZoneUnknown: return ("自动设定时区：无法读取其状态。", "Automatic time zone: Its state couldn't be read.")
        case .envAdviceAutomaticZone:
            return ("关闭“自动设定时区”。关闭定位服务也能让它失效。\n前往“系统设置”>“通用”>“日期与时间”",
                    "Turn off Set time zone automatically. Turning off Location Services also stops it.\nSystem Settings > General > Date & Time")

        case .envComputerNamePersonal:
            return ("电脑名称：似乎包含人名。同一网络中的设备、隔空投送和 App 都能看到它。",
                    "Computer name: It seems to include a person's name. Devices on your network, AirDrop and apps can all see it.")
        case .envComputerNameGeneric: return ("电脑名称：未发现人名。", "Computer name: No person's name was found in it.")
        case .envComputerNameUnknown: return ("电脑名称：无法读取。", "Computer name: It couldn't be read.")
        case .envAdviceComputerName:
            return ("把名称改为通用名称（例如 MacBook），并在“共享”中一并修改“本地主机名”。\n前往“系统设置”>“通用”>“关于本机”",
                    "Change the name to a generic one, such as MacBook. Change the local hostname in Sharing as well.\nSystem Settings > General > About")

        case .envSIPOn: return ("系统完整性保护：已打开。", "System Integrity Protection: On.")
        case .envSIPOff: return ("系统完整性保护：已关闭。", "System Integrity Protection: Off.")
        case .envSIPUnknown: return ("系统完整性保护：无法读取，或只打开了一部分。", "System Integrity Protection: Unreadable, or only partly on.")

        case .wEnvSection: return ("泄漏检测", "Leak Test")
        case .wEnvAbout: return ("查看你的 Mac 向 App 和网站透露了什么。", "See what your Mac reveals to apps and websites.")
        case .wEnvRun: return ("开始检查", "Run Check")
        case .wEnvRunning: return ("正在检查…", "Checking…")
        case .wEnvNothingFound: return ("未发现问题", "No issues found")
        case .wEnvUnavailable: return ("检测未完成：{reason}", "The leak test didn't finish: {reason}")
        case .cliEnvironmentUnavailable: return ("泄漏检测未能按时完成。", "The leak test didn't finish in time.")
        default: return protection(key)
        }
    }

    /// The 0.3.0 window and menu: how the protection stands, why, what to do, the exit and the
    /// client. Nothing here names a zone, a city, a node or an address: the window fills in only
    /// app names and the zone the helper set.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func protection(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .hlConnectingTitle: return ("正在连接助手…", "Connecting to Helper…")
        case .hlConnectingText: return ("请稍候。", "This usually takes a few seconds.")
        case .hlOffTitle: return ("保护已关闭", "Protection Is Off")
        case .hlAgentTitle: return ("受保护的 App 已暂停", "Protected Apps Are Paused")
        case .hlAgentText:
            return ("助手无响应，受保护的 App 已暂停。助手恢复且各项正常后会自动恢复运行。",
                    "ZoneCloak Helper isn't responding, so your protected apps are paused. They resume once it's back and everything checks out.")
        case .hlNotInstalledTitle: return ("ZoneCloak 尚未安装", "ZoneCloak Is Not Installed")
        case .hlNotInstalledText: return ("当前副本无法修改时区或暂停 App。请在终端中运行以下命令完成安装。", "This copy can't change your time zone or pause apps. Run the install command in Terminal.")
        case .hlNotInstalledTextNoCommand: return ("当前副本无法修改时区或暂停 App。请从发布页安装正式版本。", "This copy can't change your time zone or pause apps. Install a release from the releases page.")
        case .hlHelperSilentTitle: return ("助手无响应", "ZoneCloak Helper Isn't Responding")
        case .hlHelperSilentText: return ("助手恢复前，时区不会跟随出口。", "Until it's back, your time zone won't follow the VPN.")
        case .hlSessionEndingTitle: return ("正在注销或关机", "Logging Out or Shutting Down")
        case .hlSessionEndingText: return ("3 分钟内不会暂停 App，以便其正常退出。", "Protected apps won't be paused for up to 3 minutes, so they can quit.")
        case .hlNothingTitle: return ("尚未添加 App", "No Protected Apps")
        case .hlNothingText: return ("添加浏览器、聊天等可能暴露位置的 App。", "Add the apps that shouldn't reveal where you are.")
        case .hlFrozenTitle: return ("受保护的 App 已暂停", "Protected Apps Are Paused")
        case .hlFrozenText: return ("窗口和数据都在，下列问题解决后会自动恢复。", "Apps resume where they left off once the issues below are fixed.")
        case .hlFrozenSelf: return ("窗口和数据都在，解决后会自动恢复。", "Apps resume where they left off once this is resolved.")
        case .hlThawingTitle: return ("即将恢复运行", "Resuming Apps")
        case .hlThawingText: return ("各项已正常，几秒后恢复运行。", "Everything checks out. Your apps resume in a few seconds.")
        case .hlProtectedTitle: return ("已受保护", "Protected")
        case .hlProtectedText: return ("流量经由 VPN，系统时区与出口一致。", "All traffic goes through the VPN, and your Mac's time zone matches your VPN location.")

        case .kindNetwork: return ("网络", "Network")
        case .kindClient: return ("VPN 客户端", "VPN Client")
        case .kindExit: return ("VPN 出口", "VPN Location")
        case .kindZone: return ("时区", "Time Zone")
        case .kindSystemSetting: return ("系统设置", "System Settings")
        case .kindAgent: return ("ZoneCloak", "ZoneCloak")
        case .kindPower: return ("睡眠", "Sleep")
        case .rOffline: return ("Mac 未连接互联网。", "Your Mac isn't connected to the internet.")
        case .rNoTunnel: return ("流量未经过 VPN。", "Traffic isn't going through the VPN.")
        case .rProxyOnly: return ("只设置了系统代理，不使用代理的 App 会绕过 VPN。", "Only the system proxy is set, so apps that ignore it bypass the VPN.")
        case .rProxyNotListening: return ("系统代理指向的客户端未在运行。", "The system proxy points to a client that isn't running.")
        case .rAutomaticProxy: return ("系统代理为自动配置，无法判断哪些连接经过它。", "The system proxy is set up automatically, so ZoneCloak can't tell what goes through it.")
        case .rRouteUnknown: return ("无法判断流量经过哪个网络接口。", "ZoneCloak can't tell which network interface carries your traffic.")
        case .rIPv6OutsideTunnel: return ("IPv6 流量绕过了 VPN。", "IPv6 traffic bypasses the VPN.")
        case .rIPv6Unknown: return ("无法判断 IPv6 流量的去向。", "ZoneCloak can't tell where IPv6 traffic goes.")
        case .rDNSOutsideTunnel: return ("DNS 查询未经过 VPN，网络运营商能看到你访问的域名。", "DNS lookups bypass the VPN, so your provider can see the sites you visit.")
        case .rDNSUnknown: return ("DNS 查询由本机的程序处理，可能未经过 VPN。", "A program on your Mac handles DNS lookups, and they may not go through the VPN.")
        case .rClientNotGlobal: return ("客户端未使用全局模式，部分连接可能直连。", "The VPN client isn't in global mode, so some connections may go out directly.")
        case .rClientTunOff: return ("客户端未开启 TUN 模式，部分 App 会绕过 VPN。", "TUN mode is off, so some apps bypass the VPN.")
        case .rExitUnconfirmed: return ("VPN 出口尚未确认。", "Your VPN location hasn't been verified yet.")
        case .rExitDirect: return ("流量未经 VPN 直接连出。", "You're connected without the VPN.")
        case .rExitUnstable: return ("VPN 出口地区反复变化。", "Your VPN location keeps changing region.")
        case .rExitStoppedFollowing: return ("出口地区变化过于频繁，已停止跟随。", "ZoneCloak stopped following your VPN location because its region changed too often.")
        case .rZoneMismatch: return ("系统时区与 VPN 出口不一致。", "Your Mac's time zone doesn't match your VPN location.")
        case .rZoneChanging: return ("正在更改时区，App 暂停片刻。", "The time zone is changing, so apps are paused for a moment.")
        case .rAutomaticZoneOn: return ("“自动设定时区”已打开，系统会改回真实时区。", "“Set time zone automatically” is on, so macOS would set your real time zone back.")
        case .rAutomaticZoneUnreadable: return ("无法读取“自动设定时区”是否打开。", "ZoneCloak can't read whether “Set time zone automatically” is on.")
        case .rLocationServicesOn: return ("定位服务已打开，App 可以获取 Mac 的位置。", "Location Services is on, so apps can ask where your Mac is.")
        case .rLocationServicesUnreadable: return ("无法读取定位服务是否打开。", "ZoneCloak can't read whether Location Services is on.")
        case .rAgentSilent:
            return ("ZoneCloak 未按时向助手报告，无法确认 VPN 出口。",
                    "ZoneCloak hasn't checked in with the helper, so nothing is verifying your VPN location.")
        case .rAgentNotRegistered: return ("与助手通信的不是已安装的 ZoneCloak 副本。", "The copy of ZoneCloak talking to the helper isn't the installed one.")
        case .rSleeping: return ("Mac 即将进入睡眠。", "Your Mac is going to sleep.")
        case .rWakeUnverified: return ("Mac 刚唤醒，VPN 出口尚未确认。", "Your Mac woke up, and your VPN location hasn't been verified since.")

        case .todoTitle: return ("待处理", "Issues")
        case .adYourClient: return ("VPN 客户端", "VPN Client")
        case .adHelperTitle: return ("允许 ZoneCloak 在后台运行", "Allow ZoneCloak in Login Items")
        case .adHelperText: return ("在“允许在后台”中打开 ZoneCloak 的助手，它可能显示为 dev.lumen.helper。\n前往“系统设置”>“通用”>“登录项与扩展”", "Turn on ZoneCloak's helper under Allow in the Background. It may be listed as dev.lumen.helper.\nSystem Settings > General > Login Items & Extensions")
        case .adAgentTitle: return ("允许 ZoneCloak 在后台运行", "Allow ZoneCloak in Login Items")
        case .adAgentText: return ("在“允许在后台”中打开 ZoneCloak。否则登录后无法确认 VPN 出口。\n前往“系统设置”>“通用”>“登录项与扩展”", "Turn on ZoneCloak under Allow in the Background. Without it, nothing verifies your VPN location after you log in.\nSystem Settings > General > Login Items & Extensions")
        case .adJobNotRunningTitle: return ("注销后重新登录", "Log Out and Back In")
        case .adJobNotRunningText: return ("让 ZoneCloak 保持运行的后台项目未运行。如果重新登录后问题仍在，请重新运行安装命令。", "The background item that keeps ZoneCloak running isn't running. If this stays after you log back in, run the install command again.")
        case .adJobMissingTitle: return ("后台项目缺失", "Background Item Missing")
        case .adJobMissingText: return ("登录后 ZoneCloak 不会自动启动。", "ZoneCloak won't start when you log in.")
        case .adJobMissingTextInstall: return ("当前副本不在“应用程序”文件夹中，无法恢复后台项目。请在终端中运行安装命令。", "This copy isn't the one in Applications, so it can't restore the background item. Run the install command in Terminal.")
        case .adJobMissingTextNoCommand: return ("当前副本不在“应用程序”文件夹中，无法恢复后台项目。请从发布页安装正式版本。", "This copy isn't the one in Applications, so it can't restore the background item. Install a release from the releases page.")
        case .adReinstallTitle: return ("重新安装 ZoneCloak", "Reinstall ZoneCloak")
        case .adReinstallText: return ("与助手通信的不是已安装的副本，其检查结果不会被采用。请从发布页重新安装。", "The copy talking to the helper isn't the installed one, so its checks aren't used. Install again from the releases page.")
        case .adConnectTitle: return ("连接 {client}", "Connect {client}")
        case .adConnectText: return ("打开 {client} 并连接，同时打开 TUN 模式和全局模式。", "Open {client} and connect, with TUN mode and global mode on.")
        case .adDNSTitle: return ("让 DNS 经过 VPN", "Send DNS Through the VPN")
        case .adDNSText: return ("手动填写一个公共 DNS 服务器，{client} 的 TUN 模式会将其接入 VPN；或在 {client} 中打开设置系统 DNS 的选项。\n前往“系统设置”>“网络”>“无线局域网”>“详细信息”>“DNS”", "Enter a public DNS server manually, and {client}'s TUN mode takes it into the VPN. Or turn on {client}'s option that sets the system DNS.\nSystem Settings > Network > Wi‑Fi > Details > DNS")
        case .adIPv6Title: return ("让 IPv6 经过 VPN", "Send IPv6 Through the VPN")
        case .adIPv6Text: return ("在 {client} 的 TUN 设置中打开 IPv6。ZoneCloak 无法在此网络上关闭 IPv6。", "Turn on IPv6 in {client}'s TUN settings. ZoneCloak couldn't turn IPv6 off on this network.")
        case .adTUNTitle: return ("打开 TUN 模式", "Turn On TUN Mode")
        case .adTUNText:
            return ("在 {client} 中打开 TUN 模式（虚拟网卡），让所有 App 的流量都经过 VPN。",
                    "In {client}, turn on TUN mode (sometimes called enhanced mode) so every app uses the VPN.")
        // For a client whose TUN is off while a tunnel holds the route: it is read because the
        // system proxy points at it beside another VPN, and turning that proxy off sets it aside.
        case .adTUNBesideText: return ("流量经由另一个 VPN，而使用系统代理的 App 经由 {client}。请打开它的 TUN 模式，或关闭指向它的系统代理。\n前往“系统设置”>“网络”>“无线局域网”>“详细信息”>“代理”", "Another VPN carries your traffic, while apps that use the system proxy go through {client}. Turn on its TUN mode, or turn off the system proxy that points to it.\nSystem Settings > Network > Wi‑Fi > Details > Proxies")
        case .adGlobalTitle: return ("切换到全局模式", "Switch to Global Mode")
        case .adGlobalText: return ("在 {client} 中切换到全局模式，并选择一个节点（不要选 DIRECT）。", "In {client}, switch to global mode and choose a node, not DIRECT.")
        case .adFakeIPTitle: return ("将 DNS 模式设为 Fake-IP", "Set DNS Mode to Fake-IP")
        case .adFakeIPText: return ("{client} 自行查询域名，查询可能绕过 VPN。请将它的 DNS 模式设为 Fake-IP。", "{client} looks up names itself, and the lookups may leave outside the VPN. Set its DNS mode to Fake-IP.")
        case .adNodeTitle: return ("固定一个节点", "Choose a Single Node")
        case .adNodeText: return ("VPN 出口不断变化。请在 {client} 中固定一个节点，不要使用按速度选择或负载均衡的节点组。", "Your VPN location keeps changing. In {client}, choose one node instead of a group that picks by speed or spreads the load.")
        case .adInstallTitle: return ("完成安装 ZoneCloak", "Finish Installing ZoneCloak")
        case .adInstallText:
            return ("在终端中运行安装命令，不要加 sudo，安装器会询问一次密码。无需先退出当前副本：安装完成后它会自动退出，并打开已安装的 ZoneCloak。",
                    "Run the install command in Terminal without sudo. The installer asks for your password once. You don't need to quit this copy first. Once ZoneCloak is installed, this copy quits and the installed one opens.")
        case .adInstallTextNoCommand:
            return ("此版本没有可显示的安装命令：它不是正式版本，或没有注明发布位置。请在终端中运行随此版本发布的 install.sh（不要加 sudo），或从发布页安装正式版本。安装完成后，当前副本会自动退出，并打开已安装的 ZoneCloak。",
                    "This build has no install command to show. It isn't a release, or it doesn't say where it was published. Run the install.sh published with it in Terminal without sudo, or install a release from the releases page. Once ZoneCloak is installed, this copy quits and the installed one opens.")
        case .adNotTakenTitle: return ("换用其他地区的节点", "Choose a Node in Another Region")
        case .adNotTakenText: return ("VPN 出口可能与本机原时区相同，助手无法将其与本地网络区分。请在 {client} 中换用其他地区的节点。", "Your VPN location may be in your Mac's own time zone, so the helper can't tell it from your network. In {client}, choose a node in another region.")
        case .adZoneGuardTitle: return ("阻止时区被改回", "Stop Time Zone Changes")
        case .adZoneGuardText: return ("ZoneCloak 最多等待 10 分钟后再次设定。请关闭“自动设定时区”和定位服务，也不要手动更改时区。\n前往“系统设置”>“通用”>“日期与时间”", "ZoneCloak waits up to 10 minutes before setting it again. Turn off “Set time zone automatically” and Location Services, and don't change the time zone manually.\nSystem Settings > General > Date & Time")
        case .adAnotherTitle: return ("换一个节点", "Choose Another Node")
        case .adAnotherText:
            return ("IP 定位服务无法确定此节点的位置，或无法经此节点访问。请在 {client} 中换一个节点，然后点按“立即检查”。手动设定时区不会让 App 恢复运行。",
                    "IP location services couldn't place this node, or couldn't be reached through it. In {client}, choose another node, then click Check Now. Setting the time zone manually won't resume your apps.")
        case .adFollowTitle: return ("恢复跟随 VPN 出口", "Resume Following Your VPN Location")
        case .adFollowText:
            return ("1 小时内 VPN 出口多次变换地区，已暂停跟随。稍后会自动恢复，也可以立即恢复。",
                    "Your VPN location changed region more than once within an hour, so ZoneCloak paused following it. It resumes automatically, or you can resume now.")
        case .adLocationTitle: return ("关闭定位服务", "Turn Off Location Services")
        case .adLocationText: return ("定位服务开启时，“地图”“天气”“查找”等 App 可以得知 Mac 的真实位置，与 VPN 无关。关闭后“查找”将无法定位这台 Mac。\n前往“系统设置”>“隐私与安全性”>“定位服务”", "While Location Services is on, Maps, Weather, Find My and other apps can get your Mac's real location, whatever the VPN. Find My won't be able to locate your Mac once it's off.\nSystem Settings > Privacy & Security > Location Services")
        case .adRestartTitle: return ("重新打开 {apps}", "Restart {apps}")
        case .adRestartText_one: return ("此 App 仍在使用旧时区，重新打开后生效。", "This app reads the time zone only at launch. Restart it to use the new one.")
        case .adRestartText_other: return ("这些 App 仍在使用旧时区，重新打开后生效。", "These apps read the time zone only at launch. Restart them to use the new one.")
        case .btnOpenLoginItems: return ("打开登录项与扩展", "Open Login Items")
        case .btnOpenLocation: return ("前往定位服务", "Open Location Services")
        case .btnOpenApp: return ("打开 {app}", "Open {app}")
        case .btnFollowAgain: return ("恢复跟随…", "Resume Following…")
        case .btnRestartApps: return ("重新打开", "Restart")
        case .btnCheckNow: return ("立即检查", "Check Now")
        case .btnCheckAgain: return ("重新检查", "Check Again")
        case .btnRestoreAgentJob: return ("恢复", "Restore")
        case .btnCopyInstallCommand: return ("拷贝安装命令", "Copy Install Command")
        case .btnApplyFix: return ("启用…", "Apply…")
        case .btnRemoveApp: return ("移除…", "Remove…")
        case .btnCopyCommand: return ("拷贝命令", "Copy Command")
        case .btnOpenTerminal: return ("打开终端", "Open Terminal")
        case .btnOpenOverview: return ("前往概览", "Show Overview")
        case .btnTurnOn: return ("打开保护", "Turn On")
        case .btnSwitchOff: return ("关闭保护", "Turn Off Protection")
        case .btnSwitchOffEllipsis: return ("关闭保护…", "Turn Off Protection…")
        case .btnSetByHand: return ("手动设定", "Set Manually")
        case .exitTitle: return ("VPN 出口", "VPN Location")
        case .exitZoneLabel: return ("VPN 出口", "VPN location")
        case .exitStateLabel: return ("状态", "State")
        case .exitEvidenceLabel: return ("依据", "Verified by")
        case .exConfirmed: return ("已确认", "Verified")
        case .exManual: return ("时区已手动设定", "Time zone set manually")
        case .exChecking: return ("正在确认…", "Checking…")
        case .exCheckingNow: return ("正在检查…", "Checking…")
        case .msgCannotCheckNow: return ("现在无法检查：{reason}", "Can't check now: {reason}")
        case .exNotChecked: return ("待上方问题解决后检查", "Waiting for the issues above")
        case .exWaitingHelper: return ("等待助手响应", "Waiting for the helper")
        case .exNotYetChecked: return ("尚未检查", "Not checked yet")
        case .exUnreachable: return ("无法检查", "Couldn't be checked")
        case .exNoAgreement: return ("IP 定位服务结果不一致", "IP location services disagree")
        case .exMoved: return ("检查期间发生变化", "Changed during the check")
        case .exNotAccepted: return ("助手未确认", "Not verified by the helper")
        case .exDirect: return ("未经 VPN（直连）", "Not using the VPN")
        case .exUnstable: return ("出口地区反复变化", "Keeps changing region")
        case .exStopped: return ("已暂停跟随", "Following paused")
        case .exHelperSilent: return ("助手无响应", "Helper not responding")
        case .evThroughNode: return ("经由客户端节点", "Through your VPN server")
        case .evUnverified: return ("未确认", "Not verified")
        case .evDirect: return ("直连", "Direct connection")

        case .clientNameLabel: return ("VPN 客户端", "VPN client")
        case .clientInterfaceLabel: return ("运行模式", "Mode")
        case .clientFakeIPLabel: return ("DNS 模式", "DNS mode")
        case .clNone: return ("未识别", "Not recognized")
        case .clNotRead: return ("尚未读取", "Not read yet")
        case .clNoInterface: return ("无法读取", "Can't be read")
        case .clLocked: return ("无法读取（需要密钥）", "Can't be read (locked)")
        case .clConflicting: return ("结果冲突", "Conflicting answers")
        case .clRead: return ("{mode} · {tun}", "{mode} · {tun}")
        case .clOtherClash: return ("Clash 兼容内核", "a Clash-compatible core")
        case .modeGlobal: return ("全局模式", "Global")
        case .modeGlobalDirect: return ("全局模式（DIRECT 直连）", "Global (DIRECT)")
        case .modeRule: return ("规则模式", "Rule")
        case .modeDirect: return ("直连模式", "Direct")
        case .modeUnknown: return ("未知模式", "Unknown")
        case .tunOn: return ("TUN 已开启", "TUN On")
        case .tunOff: return ("TUN 已关闭", "TUN Off")
        case .tunUnsaid: return ("TUN 状态未知", "TUN Unknown")
        case .fakeYes: return ("Fake-IP", "Fake-IP")
        case .fakeNo: return ("真实 IP", "Real IP")
        case .fakeUnknown: return ("未知", "Unknown")
        default: return protectionPages(key)
        }
    }

    /// The 0.3.0 window, continued: the fixes, what cannot be hidden, the helper's self-test, the
    /// pages' own texts, the questions and answers, the notes about the move from 0.2, the menu.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func protectionPages(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .fixesTitle: return ("隐私加固", "Privacy Fixes")
        case .fxLocation: return ("关闭定位服务", "Location Services off")
        case .fxAutoZone: return ("关闭自动设定时区（早期版本）", "Automatic time zone off (earlier versions)")
        case .fxCity: return ("删除系统存储的城市", "Stored city removed")
        case .fxIPv6: return ("在无线局域网和以太网上关闭 IPv6", "IPv6 off on Wi‑Fi and Ethernet")
        case .fxName: return ("通用的电脑名称", "Generic computer name")
        case .fxRegion: return ("地区格式跟随 VPN 出口", "Region format follows VPN location")
        case .fxIpconfig: return ("ipconfig 不显示无线局域网名称", "Wi‑Fi name hidden from ipconfig")
        case .fsApplied: return ("已启用", "Applied")
        case .fsPending: return ("等待中", "Pending")
        case .fsCannot: return ("无法启用", "Unavailable")
        case .fsNotWanted: return ("未启用", "Not Applied")
        case .fsNotNeeded: return ("暂不需要", "Not Needed")
        case .fdLocation: return ("App 无法获取这台 Mac 的位置，“查找”也无法定位它。", "Apps can't ask where your Mac is. Find My can't locate it either.")
        case .fdAutoZone: return ("早期版本关闭了它，卸载 ZoneCloak 时会恢复。", "An earlier version turned it off. It's turned back on when you uninstall ZoneCloak.")
        case .fdCity: return ("App 无法再读取系统存储的城市。", "Apps can no longer read the city macOS stored.")
        case .fdIPv6:
            return ("当无线局域网或以太网带有运营商地址时关闭，遇到没有 IPv4 的网络会立即恢复。",
                    "Off while Wi‑Fi or Ethernet would carry your provider's address. It comes back right away on a network without IPv4.")
        case .fdName:
            return ("电脑名称、主机名、Windows 网络名（NetBIOS）和文件共享的描述只显示型号，不含你的名字。",
                    "Your computer name, host names, Windows network name (NetBIOS) and file sharing description show the model, not your name.")
        case .fdRegion:
            return ("数字和日期格式、单位、每周第一天及首选语言后标注的地区跟随 VPN 出口所在的国家或地区，语言不变。",
                    "Number and date formats, units, the first day of the week and the region of your preferred languages follow your VPN location's country. Your language doesn't change.")
        case .fdIpconfig: return ("ipconfig 不会显示这台 Mac 所连无线局域网的名称。", "ipconfig doesn't show the name of your Wi‑Fi network.")
        case .fpPending: return ("已请求，尚未完成。", "Requested, not done yet.")
        case .fpIPv6:
            return ("仅当无线局域网或以太网带有运营商的公网 IPv6 地址、且网络有 IPv4 时启用，目前并非如此。",
                    "Applied only while Wi‑Fi or Ethernet has a public IPv6 address from your provider and the network has IPv4. That isn't the case now.")
        case .fpRegion: return ("得知 VPN 出口所在的国家或地区后启用。", "Applied once the country of your VPN location is known.")
        case .fnIPv6NotNeeded:
            return ("此网络没有为这台 Mac 分配公网 IPv6 地址，流量无法由此绕过 VPN。一旦出现，ZoneCloak 会立即关闭 IPv6。",
                    "This network gives your Mac no public IPv6 address, so no traffic can bypass the VPN that way. ZoneCloak turns IPv6 off as soon as one appears.")
        case .fnNotWanted: return ("尚未请求。启用需要管理员密码。", "Not requested. Applying it requires an administrator password.")
        case .fhLocation: return ("请手动关闭。\n前往“系统设置”>“隐私与安全性”>“定位服务”", "Turn it off yourself.\nSystem Settings > Privacy & Security > Location Services")
        case .fhAutoZone: return ("请手动关闭。\n前往“系统设置”>“通用”>“日期与时间”", "Turn it off yourself.\nSystem Settings > General > Date & Time")
        case .fhCity:
            return ("请关闭“自动设定时区”，并把“最近的城市”设为 VPN 出口所在地的城市。\n前往“系统设置”>“通用”>“日期与时间”",
                    "Turn off Set time zone automatically, and choose a city in your VPN location as Closest City.\nSystem Settings > General > Date & Time")
        case .fhIPv6:
            return ("将“配置 IPv6”设为“仅本地链接”。\n前往“系统设置”>“网络”>“无线局域网”（或“以太网”）>“详细信息”>“TCP/IP”",
                    "Set Configure IPv6 to Link-Local Only.\nSystem Settings > Network > Wi‑Fi > Details > TCP/IP")
        case .fhName:
            return ("请改为通用名称，并在“共享”中一并修改“本地主机名”。\n前往“系统设置”>“通用”>“关于本机”",
                    "Give your Mac a generic name, and change the local hostname in Sharing too.\nSystem Settings > General > About")
        case .fhRegion:
            return ("请将地区改为 VPN 出口所在的地区。\n前往“系统设置”>“通用”>“语言与地区”",
                    "Choose the region of your VPN location.\nSystem Settings > General > Language & Region")
        case .fhIpconfig: return ("“系统设置”无法更改此项。除非有程序将其打开，否则它保持关闭。", "System Settings can't change this. It stays off unless a program turns it on.")

        case .chTitle: return ("无法隐藏的痕迹", "What ZoneCloak Can't Hide")
        case .chWord: return ("提示", "Info")
        case .chHelperVisible:
            return ("任何 App 都能看出装有 ZoneCloak 助手且正在运行（从它的后台项目和进程）。",
                    "Any app can see that ZoneCloak Helper is installed and running, from its background item and process.")
        case .chLinkChangeTime: return ("时区设置的修改时间会告诉 App 时区最后一次更改的时间。", "The time zone setting's change date tells apps when the time zone last changed.")
        case .chPrebootStale:
            return ("启动卷（Preboot）上的时区副本仍是之前的时区，系统完整性保护不允许助手修改它。",
                    "A copy of the time zone on the startup volume (Preboot) still shows an earlier time zone. System Integrity Protection keeps the helper from changing it.")
        case .chUnifiedLog:
            return ("系统日志保留着早先条目的 UTC 偏移。卸载后，新条目会再次带上真实的偏移。",
                    "The system log keeps the UTC offset of earlier entries. New entries show the real offset again after uninstalling.")
        case .chCityKeysReturned: return ("被删除的城市记录又出现了。", "The stored city came back after it was removed.")
        case .chLocationStillOn: return ("无法在这台 Mac 上关闭定位服务。", "Location Services couldn't be turned off on your Mac.")
        case .chWebContent:
            return ("某个受保护 App 的网页内容在助手无法暂停的进程中运行，App 暂停时它仍在运行。",
                    "Web content of a protected app runs where the helper can't pause it, so it keeps running while the app is paused.")

        case .stTitle: return ("助手诊断", "Helper Diagnostics")
        case .stAbout: return ("由 ZoneCloak 助手读取这台 Mac 的设置，不做任何更改。", "ZoneCloak Helper reads your Mac's settings. Nothing is changed.")
        case .stRun: return ("运行诊断", "Run Diagnostics")
        case .stRunning: return ("正在检查…", "Checking…")
        case .stFailed: return ("诊断没有结果：助手无响应。", "Diagnostics gave no result. The helper isn't responding.")
        case .stPassed: return ("未发现问题", "No issues found")
        case .stSIP: return ("系统完整性保护", "System Integrity Protection")
        case .stZoneList: return ("系统时区列表", "Time zone list")
        case .stResolver: return ("本机 DNS 服务", "DNS service on your Mac")
        case .stPreboot: return ("Preboot 中的时区副本", "Time zone copy in Preboot")
        case .stLocation: return ("定位服务", "Location Services")
        case .stAutoZone: return ("自动设定时区", "Automatic time zone")
        case .stSigning: return ("ZoneCloak 的签名", "ZoneCloak's signature")
        case .sdSIP:
            return ("系统完整性保护已关闭或只打开了一部分，部分结果可能与标准 Mac 不同。",
                    "System Integrity Protection is off or partly off. Some results may differ from a standard Mac.")
        case .sdZoneList:
            return ("系统没有列出时区，助手会直接替换时区链接来设定时区。",
                    "macOS didn't list its time zones, so the helper sets the time zone by replacing the time zone link itself.")
        case .sdResolver:
            return ("这台 Mac 上回答 DNS 的程序不是 ZoneCloak 认得的 VPN 客户端。如果它以 Fake-IP 响应则没有问题（见“概览”中的“DNS 模式”），否则查询可能在 VPN 之外发出。",
                    "A program on your Mac that ZoneCloak doesn't recognize as a VPN client answers DNS. That's fine if it gives Fake-IP answers, which Overview shows as the DNS mode. Otherwise, lookups may go outside the VPN.")
        case .sdPreboot:
            return ("无法读取这份副本，或它仍是之前的时区。它已列在“无法隐藏的痕迹”中。",
                    "The copy can't be read, or it still shows an earlier time zone. It's listed under What ZoneCloak Can't Hide.")
        case .sdLocation: return ("助手无法读取，是否暂停改按 ZoneCloak 读取到的结果判断。", "The helper can't read it, so pausing goes by what ZoneCloak reads instead.")
        case .sdAutoZone: return ("助手无法读取它。定位服务关闭时它不起作用。", "The helper can't read it. With Location Services off, it has no effect.")
        case .sdSigning: return ("当前副本的签名方式不符合安装程序的要求，请重新安装。", "This copy of ZoneCloak isn't signed the way the installer requires. Install it again.")
        case .svPass: return ("正常", "Passed")
        case .svAttention: return ("留意", "Warning")
        case .svFail: return ("问题", "Issue")
        case .svUnknown: return ("未知", "Unknown")
        case .appsProtectedTitle: return ("受保护的 App", "Protected Apps")
        case .appsNotYet: return ("助手尚未响应。受保护的列表由助手保存。", "The helper hasn't responded yet. It keeps the list of protected apps.")
        case .appsUnavailable:
            return ("助手无响应。这是它上次给出的列表，暂时无法更改。",
                    "The helper isn't responding. This is the last list it gave, and it can't be changed for now.")
        case .appsFreezeChildren: return ("同时暂停由它打开的程序", "Include helper processes")
        case .appsRestartStatus: return ("仍在使用旧时区", "Still on the old time zone")
        case .appsFull: return ("列表已满，最多可保护 {count} 个 App。", "The list is full. You can protect up to {count} apps.")
        case .appsFootnote3:
            return ("可保护“应用程序”文件夹中的 App。ZoneCloak、VPN 客户端、访达和系统设置除外。",
                    "Apps in an Applications folder can be protected, except ZoneCloak, VPN clients, Finder and System Settings.")
        case .appsOffBanner: return ("保护已关闭。无论 VPN 状态如何，这些 App 都不会被暂停。", "Protection is off. These apps won't be paused, whatever the VPN does.")
        case .appsAlreadyProtected: return ("{app} 已在受保护的列表中。", "{app} is already protected.")
        case .appsOtherCopyProtected:
            return ("此副本未受保护：列表中已有 {app} 的另一个副本（{path}），每个 App 只能有一个副本。如需保护此副本，请先移除 {app}，再重新添加。",
                    "This copy isn't protected because another copy of {app} is on the list: {path}. The list takes one copy per app. To protect this one, remove {app} first, then add it again.")
        case .pageNotInstalled:
            return ("当前副本尚未安装，没有助手来保护 App 或设定时区。安装方法见“概览”。",
                    "This copy of ZoneCloak is not installed, so there's no helper to protect apps or set the time zone. To install it, go to Overview.")
        case .appsCannotProtect:
            return ("无法保护 {app}：仅支持“应用程序”文件夹中的 App 和 Apple 自带的 App，且不包括 VPN 客户端、访达、系统设置和 ZoneCloak 本身。",
                    "{app} can't be protected. Only apps in an Applications folder and Apple's own apps can be, but never a VPN client, Finder, System Settings or ZoneCloak.")

        case .zoneAcceptedLabel: return ("当前时区", "Time zone")
        case .zoneNoneYet: return ("尚未设定", "Not set yet")
        case .zoneHowLabel: return ("设定方式", "Mode")
        case .zoneFollowing: return ("自动（跟随 VPN 出口）", "Automatic (follows VPN location)")
        case .zoneStopped: return ("已暂停跟随", "Following paused")
        case .zoneManual: return ("手动", "Manual")
        case .zoneUnknown: return ("助手尚未响应。时区由助手设定。", "The helper hasn't responded yet. It sets the time zone.")
        case .zoneUnavailable:
            return ("助手无响应。这是它上次给出的情况，暂时无法更改。",
                    "The helper isn't responding. This is what it said last, and nothing can be changed for now.")
        case .zoneManualTitle: return ("手动设定", "Set Manually")
        case .protectionTitle: return ("保护", "Protection")
        case .protectionToggle: return ("VPN 出口未确认时暂停 App", "Pause protected apps when the VPN can't be verified")
        case .settingsNotYet: return ("助手尚未响应，暂时无法打开或关闭保护。", "The helper hasn't responded yet, so protection can't be turned on or off.")
        case .settingsUnavailable: return ("助手无响应，暂时无法打开或关闭保护。", "The helper isn't responding, so protection can't be turned on or off.")
        case .regionTitle: return ("地区格式", "Region Format")
        case .regionNote:
            return ("包括数字和日期格式、单位（如摄氏或华氏）、每周第一天，以及首选语言后标注的地区。更改前打开的 App 可能需要重新打开才会生效。卸载后会恢复原设置。",
                    "Includes number and date formats, units such as °C or °F, the first day of the week and the region of your preferred languages. Apps opened before a change may need a restart. Your settings come back when you uninstall.")
        case .regionNowLabel: return ("当前地区", "Current region")
        case .uninstallTitle: return ("卸载 ZoneCloak", "Uninstall ZoneCloak")
        case .uninstallText:
            return ("还原 ZoneCloak 更改过的设置并移除助手。请在终端中运行此命令，它会询问一次密码。",
                    "Restores the settings ZoneCloak changed and removes ZoneCloak Helper. Run this command in Terminal. It asks for your password once.")
        case .uninstallElsewhere:
            return ("此版本没有注明发布位置。请在发布页上查找卸载命令。",
                    "This build doesn't say where it was published. Find the uninstall command on the releases page.")
        case .quitAbout: return ("退出会先关闭保护并停止本次登录中的后台代理；下次登录仍会启动。隐私加固选择会保留；仅在保护开启时生效的项目会停用。卸载 ZoneCloak 可还原其余系统设置。", "Quitting turns protection off and stops the background agent for this login; it starts again at the next login. Privacy fix choices stay saved; fixes that require protection are inactive while it's off. Uninstall ZoneCloak to restore the remaining system settings.")
        case .confirmOffTitle: return ("关闭保护？", "Turn Off Protection?")
        case .confirmOffText: return ("关闭后，即使 VPN 断开，App 也会继续运行并使用你的真实网络。", "If the VPN disconnects, protected apps will connect with your real IP address.")
        case .confirmManualTitle: return ("将时区设为“{zone}”？", "Set Time Zone to {zone}?")
        case .confirmManualText:
            return ("时区将不再跟随 VPN 出口。受保护的 App 仍需出口确认后才会运行。",
                    "Your time zone will stop following your VPN location. Protected apps still run only once your VPN location is verified.")
        case .confirmQuitText3:
            return ("如果保护已开启，退出前会请求管理员将其关闭；随后停止本次登录中的后台代理，避免几秒后自动重开。下次登录仍会启动；隐私加固选择会保留，仅在保护开启时生效的项目会停用。",
                    "If protection is on, ZoneCloak asks an administrator to turn it off before quitting. It then stops its background agent for this login, so it won't reopen in a few seconds. It starts again at the next login; privacy fix choices stay saved, while fixes that require protection are inactive.")
        case .confirmQuitNotInstalled:
            return ("当前副本尚未安装，它不修改时区，也不暂停 App，所以退出不会改变你的 Mac 上的任何设置。",
                    "This copy of ZoneCloak isn't installed. It doesn't change your time zone or pause apps, so quitting changes nothing on your Mac.")
        case .msgWaitingAdmin: return ("等待管理员授权…", "Waiting for approval…")
        case .msgNotAuthorized: return ("未获授权，未做更改。", "Not authorized. No changes were made.")
        case .msgRefused: return ("助手拒绝了此操作。", "The change couldn't be made.")
        case .msgRestartNotDone: return ("部分 App 未退出（可能在询问是否存储），请处理后重试。", "An app didn't quit. It may be asking to save changes. Answer it, then try again.")
        case .msgUnreachable: return ("助手无响应，未做更改。", "The helper isn't responding. No changes were made.")
        case .msgHelperSilent: return ("助手无响应，暂时无法更改。", "The helper isn't responding, so nothing can be changed.")
        case .msgProtectedChanged: return ("受保护的 App 已更新。", "Protected apps updated.")
        case .msgProtectionOn: return ("保护已开启。", "Protection is on.")
        case .msgProtectionOff: return ("保护已关闭。", "Protection is off.")
        case .msgManualSet: return ("时区已改为手动设定。", "The time zone is now set manually.")
        case .msgFollowing: return ("已恢复跟随 VPN 出口。", "ZoneCloak follows your VPN location again.")
        case .msgFixApplied: return ("助手正在启用这项加固。", "The helper is applying the fix.")
        case .msgDone: return ("完成。", "Done.")
        case .msgRestartWhileFrozen: return ("已暂停的 App 无法退出，请在恢复运行后再重新打开。", "Paused apps can't quit. Restart them once they resume.")
        case .msgJobRestored: return ("后台项目已恢复。", "Background item restored.")
        case .msgJobNotRestored:
            return ("无法恢复后台项目。请拷贝安装命令，在终端中运行。",
                    "The background item couldn't be restored. Copy the install command and run it in Terminal.")
        case .msgJobNotRestoredNoCommand:
            return ("无法恢复后台项目。请重新安装 ZoneCloak：在终端中运行随此版本发布的 install.sh，或从发布页安装正式版本。",
                    "The background item couldn't be restored. Install ZoneCloak again with the install.sh published with this build, or install a release from the releases page.")
        case .msgJobBackSwitchedOff:
            return ("后台项目已放回，但 ZoneCloak 在“登录项与扩展”中被关闭了。请在“允许在后台”中打开 ZoneCloak。",
                    "The background item is back, but ZoneCloak is turned off in Login Items & Extensions. Turn on ZoneCloak under Allow in the Background.")
        case .msgJobBackNotLoaded: return ("后台项目已放回，但尚未运行。请注销后重新登录。", "The background item is back but isn't running yet. Log out and back in to start it.")

        case .migScope:
            return ("0.2 版影响无规则 App 的方式已取消。0.3 直接设定系统时区，对所有 App 生效。",
                    "Version 0.2's way of reaching apps without a rule is gone. Version 0.3 sets the time zone for your whole Mac, so every app gets it.")
        case .migWasOff:
            return ("0.2 版当时处于关闭状态。0.3 从一开始就保护列表中的 App，关闭保护需要管理员密码。",
                    "Version 0.2 was turned off. Version 0.3 protects the listed apps from the start. Turning protection off requires an administrator password.")
        case .migChosenZone:
            return ("0.2 版使用你选定的时区。0.3 让整台 Mac 使用 VPN 出口所在的时区，手动设定时区需要管理员密码，并会停止跟随。",
                    "Version 0.2 used a time zone you chose. Version 0.3 gives your whole Mac the time zone of your VPN location. Setting one manually requires an administrator password and stops following.")
        case .migOwnZone:
            return ("{app} 原来有单独的时区。0.3 整台 Mac 只有一个时区：{app} 已受保护，和其他 App 一样使用 VPN 出口的时区。",
                    "{app} had its own time zone. Version 0.3 has one time zone for your whole Mac, so {app} is protected and gets your VPN location's time zone like every other app.")
        case .migRealZone:
            return ("{app} 原来保持真实时区。0.3 无法让任何 App 保持真实时区，所以它未受保护。",
                    "{app} was kept on your real time zone. Version 0.3 can't do that for any app, so it isn't protected.")
        case .migNotInstalled: return ("{app} 原来有规则，但在这台 Mac 上找不到，所以未受保护。", "{app} had a rule but isn't on this Mac, so it isn't protected.")
        case .migOutside:
            return ("{app} 装在“应用程序”文件夹之外，所以未受保护：在其他位置，任何程序都能用副本冒充它。",
                    "{app} is installed outside the Applications folders, so it isn't protected. Anywhere else, any program could replace it with a copy.")
        case .migVPNClient:
            return ("{app} 是 VPN 客户端。暂停它会切断保护所依赖的隧道，所以它未受保护。",
                    "{app} is a VPN client. Pausing it would cut the tunnel that protection depends on, so it isn't protected.")
        case .migListFull: return ("{app} 未受保护：列表已满。", "{app} isn't protected because the list was full.")
        case .migUnusable: return ("已丢弃 {count} 条无法使用的规则。", "Rules dropped because they couldn't be used: {count}.")

        case .menuHeadConnecting: return ("正在连接助手…", "Connecting to Helper…")
        case .menuHeadOff: return ("保护已关闭", "Protection Is Off")
        case .menuHeadAgent: return ("已暂停 · 助手无响应", "Paused · Helper Not Responding")
        case .menuHeadNotInstalled: return ("尚未安装", "Not Installed")
        case .menuHeadHelperSilent: return ("助手无响应", "Helper Not Responding")
        case .menuHeadSessionEnding: return ("正在注销或关机", "Logging Out or Shutting Down")
        case .menuHeadNothing: return ("尚未添加 App", "No Protected Apps")
        case .menuHeadFrozen: return ("已暂停", "Paused")
        case .menuHeadThawing: return ("即将恢复运行", "Resuming Apps")
        case .menuHeadProtected: return ("已受保护", "Protected")
        case .menuMarkFrozen: return ("已暂停", "Paused")
        default: return updates(key)
        }
    }
}

// MARK: - About ZoneCloak (0.4.2)

// What "About ZoneCloak" says (`AboutContent`). The privacy paragraphs say only what the code
// does (checked in `docs/DESIGN.md`, "关于 ZoneCloak"); the acknowledgements name the third-party
// data the app embeds, and there is no third-party code in it (Package.swift has no dependencies).
extension Strings {
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func about(_ key: StringKey) -> (zh: String, en: String)? {
        switch key {
        case .abWindowTitle: return ("关于 ZoneCloak", "About ZoneCloak")
        case .abMenuItem: return ("关于 ZoneCloak", "About ZoneCloak")
        // The app menu's item opens a window of its own and asks nothing: no ellipsis, as in every Mac app.
        case .abAppMenuItem: return ("关于 ZoneCloak", "About ZoneCloak")
        case .abVersion: return ("版本 {version} ({build})", "Version {version} ({build})")
        case .abVersionOnly: return ("版本 {version}", "Version {version}")
        case .abTagline: return ("让 Mac 的时区始终与 VPN 出口一致。", "Keeps your Mac's time zone in step with your VPN.")
        // The footer of the About window, before " · " and the licence (0.4.3).
        case .abCopyright: return ("© 2026 王宇昂", "© 2026 Wang Yu'ang")
        case .abLicense: return ("MIT 许可证", "MIT License")
        case .abViewLicense: return ("许可证", "License")
        case .abWebsite: return ("网站", "Website")
        case .abPrivacy: return ("隐私", "Privacy")
        case .abCheckForUpdates: return ("检查更新…", "Check for Updates…")
        case .abPrivacyNothing:
            return ("ZoneCloak 不收集任何关于你的信息：没有账号、没有统计，也没有崩溃报告。",
                    "ZoneCloak doesn't collect any data about you. It has no account, no analytics and no crash reports.")
        case .abPrivacyExit:
            return ("为了得知 VPN 出口，ZoneCloak 会向 ipify、Cloudflare、ipinfo 等公共 IP 服务查询出口的地址和时区，且只在流量经由 VPN 时查询，它们看到的是 VPN 的出口。",
                    "To learn your VPN location, ZoneCloak asks public IP services such as ipify, Cloudflare and ipinfo for its address and time zone, and only while traffic goes through the VPN. They see the VPN's address, not yours.")
        case .abPrivacyDNS:
            return ("为了确认 DNS 经由 VPN，它可能向本机或经 VPN 访问的 DNS 服务器发送一次随机域名查询。为了检查和固定本地网络的设置，助手只与你的路由器通信：一次公网地址查询、一次 DNS 查询和 ping。它不会查找或连接你网络中的其他设备。",
                    "To check that DNS goes through the VPN, it may send one lookup for a made-up name to a DNS server on your Mac or reached through the VPN. To check and keep your local network's settings, the helper talks only to your router: one request for the public address, one DNS lookup and a ping. It doesn't look for or connect to other devices on your network.")
        case .abPrivacyUpdates:
            return ("检查更新时连接 GitHub，请求中不含任何可识别这台 Mac 的信息。自动检查只在经由 VPN 时进行；在 VPN 之外手动检查会先征得你的同意。",
                    "Update checks go to GitHub and carry nothing that identifies your Mac. Automatic checks run only through the VPN. If you check outside the VPN, ZoneCloak asks first.")
        case .abPrivacyLocal:
            return ("VPN 客户端的信息只在本机读取，节点名称和密钥不会发往别处。设置和日志都保存在这台 Mac 上。",
                    "Your VPN client is read only on your Mac, and node names and keys never leave it. Settings and logs stay on your Mac.")
        case .abLicenseMissing:
            return ("找不到随 App 附带的许可证文件。ZoneCloak 以 MIT 许可证发布。",
                    "The license file that comes with the app couldn't be found. ZoneCloak is released under the MIT License.")
        case .abAcknowledgements:
            return ("更新校验内置 Sigstore 项目公开的 Fulcio 证书与 Rekor 公钥；时区名称对照表取自 Unicode CLDR（Unicode 许可）。App 中没有第三方代码。",
                    "Update verification embeds the Sigstore project's public Fulcio certificates and Rekor key. The time zone name tables come from Unicode CLDR (Unicode License). The app contains no third-party code.")
        case .abDone: return ("完成", "Done")
        default: return nil
        }
    }
}
