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
    case menuPause
    case menuResume
    case menuStartAtLogin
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
    case confirmRestartDetail
    case buttonCopy
    case buttonOK
    case doctorRunning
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
    case wSwitchOnDetail
    case wSwitchOffDetail
    case wTargetZone
    case wThisMac
    case wZoneNotChosen
    case wChange
    case wChoose
    case wAttention
    case wAskReopenTitle
    case wAskReopenText
    case wReopen
    case wLeaveClosed
    case wNeedsRestartTitle
    case wNeedsRestartText
    case wStaleText
    case wPausedTitle
    case wPausedText
    case wResume
    case wWaitingTitle
    case wWaitingText
    case wIneffectiveTitle
    case wIneffectiveText
    case wOpenCheck
    case wNoLoginTitle
    case wNoLoginText
    case wTurnOnLogin
    case wLoginApprovalTitle
    case wLoginApprovalText
    case wOpenLoginSettings
    case wSteps
    case wStepZone
    case wStepApps
    case wStepLogin
    case wStepCheck
    case wDone
    case wTodo
    case wAddApps
    case wManaged
    case wManageApps
    case wNotInApplications
    case wAppsSub
    case wNoRules
    case wModeTitle
    case wModeFollow
    case wModeReal
    case wModeFixed
    case wModeOther
    case wEnforceTitle
    case wEnforceAsk
    case wEnforceAuto
    case wAutoNeedsProof
    case wAutoDemoted
    case wAwaitingStatus
    case wRemove
    case wAdd
    case wAddSection
    case wAppSearch
    case wOtherApp
    case wNoAppMatch
    case wMoreApps
    case wRuleFootnote
    case wRunning
    case wZoneSub
    case wZonePickingFor
    case wZoneSearch
    case wZoneCommon
    case wZoneResults
    case wNoZoneMatch
    case wCurrent
    case wCheckSub
    case wCheckAbout
    case wCheckBrowsers
    case wCheckBrowsersDetail
    case wCheckSession
    case wCheckSessionDetail
    case wCheckRun
    case wCheckRunning
    case wCheckResult
    case wCheckPassed
    case wCheckFailed
    case wCheckAboveTested
    case wCheckUnavailable
    case wCopyReport
    case wReportCopied
    case wReport
    case wSettingsStart
    case wLoginToggle
    case wLoginOnDetail
    case wLoginOffDetail
    case wRestoreSection
    case wRestoreText
    case wRestoreButton
    case wAbout
    case wVersion
    case wUpdateText
    case wOpenReleases
    case wQuitButton
    case wConfirmRestoreTitle
    case wConfirmRestoreText
    case wConfirmRestoreButton
    case wConfirmQuitTitle
    case wConfirmQuitText
    case wPendingRestart
    case wRestoreSwitchedOff
    case wWrongZoneRunning
    case wNotManaged
    case wKeptClosed
    case stateAwaitingAnswer
    case wStaleOffText
    case wAppsProtectionOff
    case wSwitchOnButton
    case wEvidenceVerified
    case wEvidenceInjected
    case wEvidencePresumed
    case wEvidenceNative
    case wExternalText
    case wQuitting
    case wRuleSet
    case wCannotHaveRule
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
    case wEnvFound
    case wEnvUnavailable
    case wLimitsBanner
    case wLimitsCheck
    case cliEnvironmentUnavailable

    // 0.3.0: the window and the status menu of the protection (spec v2 §4).
    case hlConnectingTitle
    case hlConnectingText
    case hlOffTitle
    case hlOffText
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
    case hlThawingTitle
    case hlThawingText
    case hlProtectedTitle
    case hlProtectedText
    case reasonsTitle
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
    case adRestartText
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
    case btnAddApp
    case btnCopyCommand
    case btnOpenTerminal
    case btnOpenOverview
    case btnGotIt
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
    case clientTitle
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
    case chAbout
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
    case stFound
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
    case appsSub3
    case appsProtectedTitle
    case appsNone3
    case appsNotYet
    case appsUnavailable
    case appsFreezeChildren
    case appsFreezeChildrenDetail
    case appsSwitchOffNeedsAdmin
    case appsRestartStatus
    case appsFull
    case appsFootnote3
    case appsOffBanner
    case appsCannotProtect
    case appsAlreadyProtected
    case appsOtherCopyProtected
    case pageNotInstalled
    case zoneSub3
    case zoneAcceptedLabel
    case zoneNoneYet
    case zoneHowLabel
    case zoneFollowing
    case zoneStopped
    case zoneManual
    case zoneUnknown
    case zoneUnavailable
    case zoneManualTitle
    case zoneManualAbout
    case checkSub3
    case protectionTitle
    case protectionToggle
    case protectionOnDetail
    case protectionOffDetail
    case settingsNotYet
    case settingsUnavailable
    case regionTitle
    case regionNote
    case regionNowLabel
    case updateText3
    case uninstallTitle
    case uninstallText
    case uninstallElsewhere
    case quitAbout
    case confirmRestartDetail3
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
    case migTitle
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
    case menuWhy
    case menuMarkFrozen
    case menuMoreToDo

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
    case updAgoMinutes
    case updAgoHours
    case updAgoDays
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
    case abAuthor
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
    case autoTitle
    case autoNotifyToggle
    case autoNotifyOnDetail
    case autoNotifyOffDetail
    case autoRestartToggle
    case autoRestartOnDetail
    case autoRestartOffDetail
    // Adding several apps at once, and the first suggestions.
    case appsSuggestTitle
    case appsSuggestAbout
    case appsSuggestBrowser
    case appsSuggestChat
    case appsSuggestAssistant
    case appsPickToggle
    case btnProtectPicked
    case btnAddPicked
    case btnAddOne
    case appsPickNone
    case appsPickTooMany
    case msgWorking
    // Following that resumes by itself.
    case zoneResumesBySelf
    case appsSubFreeAdds
    case hlOffTextFree
    case protectionOffDetailFree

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
    case copyCommandHelp
    // (redesign keys go above this line)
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
        let pair = about(key) ?? table(key)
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
        case .externalInstances: return ("外部实例 {count} 个", "{count} external instance(s)")
        case .keepWarmPaused: return ("保温已暂停", "keep-warm paused")

        case .actionRestart: return ("重启", "Restart")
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
        case .menuPause: return ("暂停", "Pause")
        case .menuResume: return ("启用", "Resume")
        case .menuStartAtLogin: return ("登录时启动", "Start at Login")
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
        case .cliRestoreDone: return ("已还原 {count} 处改动", "{count} change(s) undone")
        case .cliRestoreConflict: return ("未还原（之后被别人改过）：{target}", "left alone (changed by someone else since): {target}")
        case .cliRestoreFailed: return ("还原失败：{target}", "could not undo: {target}")
        case .cliStillDisguised:
            return ("仍带着伪装时区在运行，退出后恢复：{apps}", "still running with the disguised zone until they are quit: {apps}")
        case .cliSystemZoneReminder:
            return ("系统时区仍是 {zone}，原来是 {home}，请到系统设置里改回。",
                    "The system time zone is still {zone}; it was {home}. Change it back in System Settings.")
        case .cliQuitting: return ("正在退出", "quitting")
        case .cliNotRunning: return ("ZoneCloak 没有在运行", "ZoneCloak is not running")
        case .cliNoAnswer: return ("ZoneCloak 没有应答", "ZoneCloak did not answer")
        case .cliCannotStart: return ("无法启动 ZoneCloak", "ZoneCloak could not be started")
        case .cliLoginItemOn: return ("登录时启动：已开启", "start at login: on")
        case .cliLoginItemOff: return ("登录时启动：已关闭", "start at login: off")
        case .cliLoginItemNeedsApproval:
            return ("登录项已登记，但需要你在 系统设置 → 通用 → 登录项 里允许", "registered, but it needs your approval in System Settings → General → Login Items")
        case .cliLoginItemFailed: return ("登录项设置失败：{reason}", "the login item could not be changed: {reason}")
        case .cliCannotManageSelf: return ("不能给 ZoneCloak 自己设规则", "ZoneCloak cannot manage itself")
        case .cliCannotManageSystem: return ("{app} 是系统组件，不能设规则", "{app} is part of the system and cannot be managed")
        case .cliWriteFailed: return ("设置没有保存成功", "the settings could not be saved")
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
        case .cliRestoreSwitchedOff: return ("总开关已关闭；需要时运行 zonecloak enable", "The master switch is now off; run zonecloak enable to use it again.")
        case .cliInvalidRequest: return ("请求无效：{reason}", "the request was not valid: {reason}")
        case .cliShuttingDown: return ("ZoneCloak 正在退出，请求没有执行", "ZoneCloak is quitting; the request was not carried out")
        case .cliDoctorUnavailable: return ("自检现在无法运行", "the self-check cannot run right now")
        case .confirmRestartMessage: return ("重启 {apps}？", "Restart {apps}?")
        case .confirmRestartDetail:
            return ("应用会先退出，再带着应有的时区重新打开。隐私窗口、未提交的表单、进行中的下载和通话可能丢失。",
                    "The app quits and is reopened with the zone it should have. Private windows, unsent forms, downloads and calls in progress may be lost.")
        case .buttonCopy: return ("拷贝", "Copy")
        case .buttonOK: return ("好", "OK")
        case .doctorRunning: return ("自检进行中，大约需要半分钟…", "Self-check in progress; this takes about half a minute…")
        case .noticeFileReset: return ("{file} 无法读取，已另存并重置", "{file} could not be read; it was set aside and reset")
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
        case .menuOpenWindow: return ("打开 ZoneCloak…", "Open ZoneCloak…")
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
        case .wNavApps: return ("应用", "Apps")
        case .wNavZone: return ("时区", "Time Zone")
        case .wNavCheck: return ("自检", "Self-check")
        case .wNavSettings: return ("设置", "Settings")
        case .wSwitchOn: return ("保护已开启", "Protection is on")
        case .wSwitchOff: return ("保护已关闭", "Protection is off")
        case .wSwitchOnDetail:
            return ("受管应用由 ZoneCloak 启动或重启时带着它的时区。从别处（程序坞、链接）启动的先以真实时区运行；那不是它该用的时区时，这里会把它列为待重启，规则设为“自动重启一次”的则被重启一次。",
                    "A managed app gets its zone when ZoneCloak starts or restarts it. Started elsewhere (the Dock, a link) it first runs in the real zone; where that is not its zone it is listed here as needing a restart, or is restarted once if its rule says so.")
        case .wSwitchOffDetail: return ("关闭期间不启动也不重启任何应用；已在运行的应用保持原样。", "While it is off nothing is started or restarted; apps that are running stay as they are.")
        case .wTargetZone: return ("目标时区", "Target zone")
        case .wThisMac: return ("本机时区", "This Mac's zone")
        case .wZoneNotChosen: return ("尚未选择（暂用本机时区）", "Not chosen yet (this Mac's zone is used)")
        case .wChange: return ("更改…", "Change…")
        case .wChoose: return ("选择…", "Choose…")
        case .wAttention: return ("需要处理", "Needs attention")
        case .wAskReopenTitle: return ("ZoneCloak 退出了 {app}，还没有重开", "ZoneCloak quit {app} and has not reopened it")
        case .wAskReopenText: return ("可能是 ZoneCloak 当时被中断了，也可能是重开没有成功。要现在带着它的时区重开吗？", "ZoneCloak may have been interrupted, or reopening the app did not work. Reopen it now with its zone?")
        case .wReopen: return ("重开", "Reopen")
        case .wLeaveClosed: return ("不用了", "Leave It Closed")
        case .wNeedsRestartTitle: return ("{app} 待重启", "{app} needs a restart")
        case .wNeedsRestartText: return ("它正在运行，但带着的不是它该用的时区。重启一次即可。", "It is running, but not with the zone it should have. One restart puts that right.")
        case .wStaleText: return ("它不再受管，却还带着之前的时区在运行。重启一次即可恢复。", "It is no longer managed, yet still runs with the earlier zone. One restart puts that right.")
        case .wPausedTitle: return ("{app} 的自动重启已暂停", "Automatic restarts of {app} are paused")
        case .wPausedText: return ("它在短时间内被自动重启了好几次，ZoneCloak 不再自动处理它。", "It was restarted automatically several times in a short while, and ZoneCloak has stopped doing so.")
        case .wResume: return ("恢复自动重启", "Resume")
        case .wWaitingTitle: return ("正在等 {app} 退出", "Waiting for {app} to quit")
        case .wWaitingText: return ("已经请它退出，它还没有退出。你手动退出后，ZoneCloak 会带着它的时区重开它。", "It was asked to quit and has not. Quit it yourself, and ZoneCloak reopens it with its zone.")
        case .wIneffectiveTitle: return ("时区没有在 {app} 里生效", "The zone has no effect in {app}")
        case .wIneffectiveText: return ("它是带着目标时区启动的，但检查显示它用的仍是别的时区。运行自检可以看出这台 Mac 上哪一步不成立。", "It was started with the target zone, yet a check shows it using another one. The self-check tells which step fails on this Mac.")
        case .wOpenCheck: return ("打开自检", "Open Self-check")
        case .wNoLoginTitle: return ("开机后不会自动保护", "No protection after this Mac restarts")
        case .wNoLoginText: return ("ZoneCloak 没有设为登录时启动。重启电脑后，在你打开它之前启动的应用用的都是真实时区。", "ZoneCloak is not set to start at login. After a restart, apps opened before you open ZoneCloak run in the real zone.")
        case .wTurnOnLogin: return ("开启登录时启动", "Start at Login")
        case .wLoginApprovalTitle: return ("登录项还需要批准", "The login item still needs approval")
        case .wLoginApprovalText: return ("ZoneCloak 已登记为登录项，但要在“系统设置 > 通用 > 登录项”里允许之后才会生效。", "ZoneCloak is registered as a login item, but that takes effect only once it is allowed in System Settings > General > Login Items.")
        case .wOpenLoginSettings: return ("打开系统设置", "Open System Settings")
        case .wSteps: return ("开始使用", "Getting started")
        case .wStepZone: return ("选择目标时区", "Choose the target zone")
        case .wStepApps: return ("添加要管理的应用", "Add the apps to manage")
        case .wStepLogin: return ("设为登录时启动", "Have ZoneCloak start at login")
        case .wStepCheck: return ("运行一次自检", "Run the self-check once")
        case .wDone: return ("已完成", "Done")
        case .wTodo: return ("待办", "To do")
        case .wAddApps: return ("添加应用…", "Add Apps…")
        case .wManaged: return ("受管的应用", "Managed apps")
        case .wManageApps: return ("管理应用…", "Manage Apps…")
        case .wNotInApplications: return ("ZoneCloak 没有在“应用程序”文件夹里运行，登录时启动和自检可能不可靠。请用发布页上的安装命令安装一次。", "ZoneCloak is not running from the Applications folder; starting at login and the self-check may be unreliable. Install it once with the command on the releases page.")
        case .wAppsSub:
            return ("选择要管理的应用和各自的时区。应用由 ZoneCloak 启动或重启时带着它的时区；从别处（程序坞、链接）启动的先以真实时区运行，之后怎么办由“在 ZoneCloak 之外启动时”决定。",
                    "Choose the apps to manage and the zone of each. An app gets its zone when ZoneCloak starts or restarts it; started elsewhere (the Dock, a link) it first runs in the real zone, and “When started outside ZoneCloak” says what happens then.")
        case .wNoRules: return ("还没有受管的应用。在下面添加浏览器或其他应用。", "No managed apps yet. Add a browser or another app below.")
        case .wModeTitle: return ("时区", "Zone")
        case .wModeFollow: return ("跟随目标时区（{zone}）", "Follow the target zone ({zone})")
        case .wModeReal: return ("保持真实时区（{zone}）", "Keep the real zone ({zone})")
        case .wModeFixed: return ("固定：{zone}", "Always {zone}")
        case .wModeOther: return ("固定为其他时区…", "Always another zone…")
        case .wEnforceTitle: return ("在 ZoneCloak 之外启动时", "When started outside ZoneCloak")
        case .wEnforceAsk: return ("只提示", "Only say so")
        case .wEnforceAuto: return ("自动重启一次", "Restart it once")
        case .wAutoNeedsProof: return ("这台 Mac 的系统比测试过的新，自动重启暂时按“只提示”执行。等你用 ZoneCloak 里的“重启”按钮重启它一次、过程正常之后才会生效。", "This Mac's system is newer than what was tested, so for now this works like “only say so”. It becomes automatic once a restart of the app with the Restart button in ZoneCloak has gone through without trouble.")
        case .wAutoDemoted: return ("上次请它退出没有成功，自动重启已降为“只提示”。用 ZoneCloak 里的“重启”按钮成功重启它一次后恢复。", "Asking it to quit did not work last time, so this now works like “only say so”. One successful restart with the Restart button in ZoneCloak turns it back on.")
        case .wAwaitingStatus: return ("已被 ZoneCloak 退出，尚未重开", "quit by ZoneCloak, not reopened yet")
        case .wRemove: return ("移除", "Remove")
        case .wAdd: return ("添加", "Add")
        case .wAddSection: return ("添加应用", "Add an app")
        case .wAppSearch: return ("搜索已安装的应用", "Search installed apps")
        case .wOtherApp: return ("其他…", "Other…")
        case .wNoAppMatch: return ("没有匹配的应用。点“其他…”可以从磁盘上选。", "No app matches. “Other…” lets you pick one from disk.")
        case .wMoreApps: return ("还有 {count} 个，输入名字查找。", "{count} more; type a name to find them.")
        case .wRuleFootnote:
            return ("规则在 ZoneCloak 下一次启动或重启该应用时生效。在那之前，已在运行的应用保持它现有的时区，从别处（程序坞、链接）启动的用的是真实时区。",
                    "A rule applies when ZoneCloak next starts or restarts the app. Until then an app that is already running keeps the zone it has, and one started elsewhere (the Dock, a link) runs in the real zone.")
        case .wRunning: return ("正在运行", "running")
        case .wZoneSub: return ("设为“跟随目标时区”的应用，由 ZoneCloak 启动或重启时用的就是这个时区。", "Apps set to follow the target zone get this zone when ZoneCloak starts or restarts them.")
        case .wZonePickingFor: return ("正在为 {app} 选择固定时区。选中后只影响这个应用。", "Choosing the zone {app} always uses. It affects this app only.")
        case .wZoneSearch: return ("按城市或时区名搜索，如 东京、Tokyo、Asia/Tokyo", "Search by city or zone name, such as Tokyo or Asia/Tokyo")
        case .wZoneCommon: return ("常用", "Common")
        case .wZoneResults: return ("搜索结果", "Results")
        case .wNoZoneMatch: return ("没有找到“{query}”。试试城市的英文名，或 Asia/Tokyo 这样的时区名。", "Nothing found for “{query}”. Try the English name of a city, or a zone name such as Asia/Tokyo.")
        case .wCurrent: return ("当前", "Current")
        case .wCheckSub: return ("检查时区在这台 Mac 上是否真的生效。", "Checks whether the zone really takes effect on this Mac.")
        case .wCheckAbout: return ("自检会把 ZoneCloak 自带的小程序实际启动几次，看它读到的时区对不对。它不会退出或重启你的应用。", "The self-check starts ZoneCloak's own small helper a few times and looks at the zone it reads. It never quits or restarts your apps.")
        case .wCheckBrowsers: return ("同时检查已安装的浏览器", "Also check the installed browsers")
        case .wCheckBrowsersDetail: return ("Chrome、Edge、Firefox 各用一个临时配置打开几秒；Safari 只在它没有运行时检查。", "Chrome, Edge and Firefox are each opened for a few seconds with a throw-away profile; Safari only when it is not running.")
        case .wCheckSession: return ("同时检查会话变量", "Also check session-wide variables")
        case .wCheckSessionDetail: return ("会把一个测试时区写进登录会话几秒钟，随后撤销。", "Puts a test zone into the login session for a few seconds, then takes it back.")
        case .wCheckRun: return ("运行自检", "Run the Self-check")
        case .wCheckRunning: return ("正在检查，可能需要一两分钟…", "Checking; this can take a minute or two…")
        case .wCheckResult: return ("结果", "Result")
        case .wCheckPassed: return ("核心机制在这台 Mac 上有效。", "The core mechanism works on this Mac.")
        case .wCheckFailed: return ("有检查没有通过，见下。", "Some checks did not pass; see below.")
        case .wCheckAboveTested: return ("这台 Mac 的系统高于测试过的最高版本（{tested}）。把报告发给开发者，有助于确认兼容性。", "This Mac's system is newer than the newest one tested ({tested}). Sending the report to the developer helps to confirm that it works.")
        case .wCheckUnavailable: return ("自检没有完成：{reason}", "The self-check did not finish: {reason}")
        case .wCopyReport: return ("拷贝报告", "Copy the Report")
        case .wReportCopied:
            return ("报告已拷贝。60 秒后剪贴板会被清空，请尽快粘贴。", "The report is on the clipboard. It is cleared after 60 seconds, so paste it soon.")
        case .wReport: return ("报告全文", "The report")
        case .wSettingsStart: return ("启动", "Starting")
        case .wLoginToggle: return ("登录时启动 ZoneCloak", "Start ZoneCloak at login")
        case .wLoginOnDetail: return ("登录后在菜单栏里运行，不弹出窗口。", "Runs in the menu bar after login, without showing its window.")
        case .wLoginOffDetail: return ("关闭时，重启电脑后要手动打开 ZoneCloak 才有保护。", "When off, there is no protection after a restart until you open ZoneCloak.")
        case .wRestoreSection: return ("还原", "Restoring")
        case .wRestoreText: return ("撤销 ZoneCloak 在它自己的文件之外做过的每一处改动，并关闭保护。应用的规则保留。", "Undoes every change ZoneCloak made outside its own files and switches protection off. The rules for apps are kept.")
        case .wRestoreButton: return ("全部还原…", "Restore Everything…")
        case .wAbout: return ("关于", "About")
        case .wVersion: return ("版本", "Version")
        case .wUpdateText: return ("更新或卸载：到发布页找到对应的命令，在“终端”里运行一次。", "To update or uninstall: find the command on the releases page and run it once in Terminal.")
        case .wOpenReleases: return ("打开发布页", "Open the Releases Page")
        case .wQuitButton: return ("退出 ZoneCloak…", "Quit ZoneCloak…")
        case .wConfirmRestoreTitle: return ("全部还原？", "Restore everything?")
        case .wConfirmRestoreText: return ("登录项和 ZoneCloak 在系统里设置过的其他内容会被撤销，保护关闭。仍带着目标时区运行的应用保持原样，直到你重启它们。", "The login item and whatever else ZoneCloak set on the system are taken back, and protection is switched off. Apps still running with the target zone stay as they are until you restart them.")
        case .wConfirmRestoreButton: return ("全部还原", "Restore Everything")
        case .wConfirmQuitTitle: return ("退出 ZoneCloak？", "Quit ZoneCloak?")
        case .wConfirmQuitText: return ("退出后不再有保护：之后启动的应用使用真实时区，已在运行的应用保持不变。", "After it quits there is no protection: apps started from then on use the real zone; apps that are running stay as they are.")
        case .wPendingRestart: return ("{count} 个应用待重启，见“概览”。", "{count} app(s) need a restart; see Overview.")
        case .wRestoreSwitchedOff: return ("保护已关闭；需要时在“概览”里重新打开。", "Protection is now off; switch it on again in Overview when you want it.")
        case .wWrongZoneRunning: return ("{app} 正带着别的时区运行，没有交给它任何东西。先重启它。", "{app} is running in a different zone; nothing was handed to it. Restart it first.")
        case .wNotManaged: return ("{app} 没有规则。先在“应用”里添加它。", "{app} has no rule. Add it under Apps first.")
        case .wKeptClosed: return ("{app} 保持关闭，ZoneCloak 不会重开它。", "{app} stays closed; ZoneCloak will not reopen it.")
        case .stateAwaitingAnswer: return ("已被退出，等你决定是否重开", "was quit; waiting for you to say whether to reopen it")
        case .wStaleOffText:
            return ("保护已关闭，它却还带着之前给它的时区在运行。重启一次即可回到真实时区。",
                    "Protection is off, yet it still runs with the zone it was given. One restart returns it to the real zone.")
        case .wAppsProtectionOff:
            return ("保护已关闭：现在启动的应用都用真实时区，规则暂不生效。", "Protection is off: apps started now use the real zone, and the rules below are not applied.")
        case .wSwitchOnButton: return ("开启保护", "Switch On")
        case .wEvidenceVerified: return ("检查确认它用的就是它该用的时区。", "A check has confirmed that it uses the zone it should.")
        case .wEvidenceInjected:
            return ("它是带着该用的时区启动的。应用内部的效果没有单独检查；“自检”检查的是这台 Mac 上的机制。",
                    "It was started with the zone it should have. The effect inside the app was not checked on its own; the self-check tests the mechanism on this Mac.")
        case .wEvidencePresumed:
            return ("按它的启动方式推断，它用的应该是该用的时区；没有直接证据。", "Going by how it was started it should be using the right zone; there is no direct evidence.")
        case .wEvidenceNative:
            return ("它该用的时区就是这台 Mac 自己的时区，不需要改动任何东西。", "The zone it should have is this Mac's own, so nothing has to be changed.")
        case .wExternalText:
            return ("“外部实例”是别的程序按自己的方式启动的（例如带着专用的参数），ZoneCloak 不动它们。",
                    "“External” instances were started by something else in its own way (with arguments of its own, for instance); ZoneCloak leaves them alone.")
        case .wQuitting: return ("ZoneCloak 正在退出…", "ZoneCloak is quitting…")
        case .wRuleSet: return ("{app}：{mode}；在 ZoneCloak 之外启动时：{enforce}", "{app}: {mode}; when started outside ZoneCloak: {enforce}")
        case .wCannotHaveRule: return ("{app} 不能添加规则。", "{app} cannot have a rule.")
        default: return environment(key)
        }
    }

    /// The environment check. Its lines say what is the case and what to do, never a zone name,
    /// a city, a computer name or an address: the report is made to be pasted elsewhere.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func environment(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .envVerdictGood: return ("正常", "OK")
        case .envVerdictInfo: return ("说明", "Note")
        case .envVerdictAttention: return ("注意", "Look")
        case .envVerdictProblem: return ("问题", "Problem")
        case .envReportTitle: return ("ZoneCloak {version} 环境检查 · macOS {os}", "ZoneCloak {version} environment check · macOS {os}")
        case .envReportPrivacy:
            return ("报告只写结论，不含时区名、城市、电脑名称和任何地址。", "The report holds conclusions only: no zone names, cities, computer names or addresses.")

        case .envVPNTunnel:
            return ("VPN：去往互联网的流量走隧道网卡。客户端按规则让哪些连接直连，从这里看不出来；需要保护时请用全局模式。",
                    "VPN: traffic to the internet goes through a tunnel interface. Which connections the client sends direct by its rules cannot be seen from here; use global mode when protection matters.")
        case .envVPNProxyNotListening:
            return ("VPN：系统代理指向这台 Mac 上的一个端口，那里却没有程序在监听，代理客户端可能已经退出。遵从系统代理的应用连不上网，其余的直接用真实网络。",
                    "VPN: the system proxy points at a port on this Mac where nothing listens; the proxy client may have quit. Apps that follow the system proxy cannot connect, the rest use the real network directly.")
        case .envVPNOffline: return ("网络：没有去往互联网的路由（没有联网）。", "Network: there is no route to the internet (offline).")
        case .envVPNNone:
            return ("VPN：去往互联网的流量走 Wi‑Fi 或以太网，也没有设系统代理：所有应用都直接用真实网络。（若是路由器在替这台 Mac 走代理，这里看不出来。）",
                    "VPN: traffic to the internet goes through Wi‑Fi or Ethernet and no system proxy is set: every app uses the real network directly. (If a router proxies for this Mac, that cannot be seen from here.)")
        case .envVPNUnknown:
            return ("VPN：看不出去往互联网的流量走哪块网卡，也没有设系统代理。", "VPN: it cannot be told which interface traffic to the internet uses, and no system proxy is set.")
        case .envVPNProxyOnly:
            return ("VPN：只开了系统代理，流量不走隧道网卡。不遵从系统代理的应用（多数命令行工具、部分原生应用、所有 UDP 流量）直接用真实网络。",
                    "VPN: only the system proxy is on; traffic does not go through a tunnel interface. Apps that ignore the proxy (most command-line tools, some native apps, all UDP traffic) use the real network directly.")
        case .envVPNProxyRemote:
            return ("VPN：系统代理指向另一台机器，流量不走隧道网卡。不遵从系统代理的应用直接用真实网络。",
                    "VPN: the system proxy points at another machine and traffic does not go through a tunnel interface. Apps that ignore the proxy use the real network directly.")
        case .envVPNAutomaticProxy:
            return ("VPN：系统代理用的是自动配置，哪些连接走代理由配置逐个决定；流量不走隧道网卡。",
                    "VPN: the system proxy is configured automatically, which decides connection by connection; traffic does not go through a tunnel interface.")
        case .envAdviceUseTUN:
            return ("在客户端里打开 TUN（增强模式），让所有应用的流量都进入隧道。", "Turn on TUN (enhanced mode) in the client, so that every app's traffic enters the tunnel.")
        case .envAdviceProxyNotListening:
            return ("启动 VPN 客户端，或在系统设置里关掉代理。", "Start the VPN client, or turn the proxy off in System Settings.")

        case .envIPv6None:
            return ("IPv6：没有去往互联网的 IPv6 路由，不会有 IPv6 流量绕开隧道。", "IPv6: there is no IPv6 route to the internet, so no IPv6 traffic can go around the tunnel.")
        case .envIPv6Tunnel: return ("IPv6：去往互联网的 IPv6 流量也走隧道网卡。", "IPv6: IPv6 traffic to the internet goes through the tunnel interface too.")
        case .envIPv6Physical:
            return ("IPv6：去往互联网的 IPv6 流量走 Wi‑Fi 或以太网，绕开了 VPN：能用 IPv6 访问的网站和应用看到的是真实地址。",
                    "IPv6: IPv6 traffic to the internet goes through Wi‑Fi or Ethernet, around the VPN: sites and apps reached over IPv6 see the real address.")
        case .envIPv6Unknown: return ("IPv6：看不出 IPv6 流量走哪块网卡。", "IPv6: it cannot be told which interface IPv6 traffic uses.")
        case .envAdviceIPv6LinkLocal:
            return ("系统设置 > 网络 > Wi‑Fi（或以太网）> 详细信息… > TCP/IP，把“配置 IPv6”改成“仅本地链接”。",
                    "System Settings > Network > Wi‑Fi (or Ethernet) > Details… > TCP/IP: set Configure IPv6 to Link-local only.")
        case .envAdviceIPv6Tunnel:
            return ("这个网络只有 IPv6，关掉它会断网：在客户端里打开 IPv6，让隧道也接管 IPv6 流量。",
                    "This network has only IPv6, and turning it off would cut the Mac off: turn IPv6 on in the client, so that the tunnel takes IPv6 traffic too.")
        case .envAdviceIPv6OnlyNetwork:
            return ("这个网络只有 IPv6，地址去不掉：要藏住它，就换一个有 IPv4 的网络，或让路由器替这台 Mac 走 VPN。",
                    "This network has only IPv6, so the address cannot go: to hide it, use a network with IPv4, or have a router take this Mac through the VPN.")
        case .envIPv6AddressPresent:
            return ("IPv6 地址：Wi‑Fi、以太网等不是隧道的网卡上有运营商分配的公网 IPv6 地址。任何应用不用联网就能读到它，地址前缀指向你的运营商和所在国家。",
                    "IPv6 address: an interface that is not a tunnel (Wi‑Fi, Ethernet and the like) holds a public IPv6 address from the provider. Any app can read it without going online, and its prefix points to your provider and country.")
        case .envIPv6AddressAbsent:
            return ("IPv6 地址：不是隧道的网卡上都没有公网 IPv6 地址。", "IPv6 address: no interface outside the tunnel holds a public IPv6 address.")

        case .envDNSPhysical:
            return ("DNS：至少有一个 DNS 服务器经 Wi‑Fi 或以太网访问，绕开了 VPN：它（通常是运营商或路由器）看得到你查询的域名，网页的 DNS 泄漏测试也看得到它。",
                    "DNS: at least one DNS server is reached through Wi‑Fi or Ethernet, around the VPN: it (usually the provider or the router) sees the names you look up, and a web DNS leak test sees it.")
        case .envDNSBound:
            return ("DNS：DNS 服务器是网络自动下发的，系统把对它们的查询绑在 Wi‑Fi 或以太网上，查询绕开了隧道：运营商或路由器看得到你查询的域名，网页的 DNS 泄漏测试也看得到它们。",
                    "DNS: the DNS servers were handed out by the network, and the system binds queries to them to Wi‑Fi or Ethernet, so they go around the tunnel: the provider or the router sees the names you look up, and a web DNS leak test sees them.")
        case .envDNSUnknown:
            return ("DNS：读不到系统的 DNS 服务器，或看不出它们走哪块网卡。", "DNS: the system's DNS servers could not be read, or which interface they use could not be told.")
        case .envDNSLocal:
            return ("DNS：系统的 DNS 查询交给这台 Mac 上的一个程序回答（多半是 VPN 客户端）。它是谁、自己再向哪里查询，从这里看不出来。",
                    "DNS: the system's DNS queries go to a program on this Mac (most likely the VPN client). Which program, and where it asks in turn, cannot be seen from here.")
        case .envDNSNoRoute: return ("DNS：没有去往 DNS 服务器的路由。", "DNS: there is no route to the DNS servers.")
        case .envDNSFakeIP:
            return ("DNS：系统的 DNS 服务器是隧道里由 VPN 客户端回答的地址。客户端自己向上游查询时是否也经代理，从这里看不出来。",
                    "DNS: the system's DNS server is an address inside the tunnel that the VPN client answers. Whether the client's own upstream queries go through the proxy as well cannot be seen from here.")
        case .envDNSTunnel:
            return ("DNS：系统的 DNS 服务器经隧道访问。VPN 客户端自己向上游查询时是否也经代理，从这里看不出来。",
                    "DNS: the system's DNS servers are reached through the tunnel. Whether the VPN client's own upstream queries go through the proxy as well cannot be seen from here.")
        case .envAdviceDNS:
            return ("系统设置 > 网络 > Wi‑Fi（或以太网）> 详细信息… > DNS：手动填一个经隧道访问的 DNS 服务器（例如 VPN 客户端提供的 DNS 地址），或打开客户端里设置系统 DNS 的选项。网络自动下发的 DNS 会被系统绑在 Wi‑Fi 上，手动填的不会；路由器的地址则总是直接走 Wi‑Fi。",
                    "System Settings > Network > Wi‑Fi (or Ethernet) > Details… > DNS: enter by hand a DNS server the tunnel carries (the DNS address the VPN client offers, for example), or turn on the client's option that sets the system DNS. The system binds DNS handed out by the network to Wi‑Fi, but not servers entered by hand; the router's address is always reached straight over Wi‑Fi.")
        case .envAdviceDNSLocal:
            return ("在客户端里用假 IP（fake-ip）模式：那样域名在 VPN 里应答，ZoneCloak 也认可。否则请把系统 DNS 改成一个手动填写的公共 DNS 服务器，由客户端的 TUN 劫持到隧道里。",
                    "Use fake-IP mode in the client: names are then answered inside the VPN, and ZoneCloak accepts it. Otherwise set the system DNS to a public server entered by hand, which the client's TUN takes into the tunnel.")

        case .envZoneIsTarget:
            return ("系统时区：就是 ZoneCloak 为 VPN 出口设定的时区，所有应用看到的都是它。",
                    "System zone: it is the zone ZoneCloak set for the VPN exit, and every app sees it.")
        case .envZoneNotTarget:
            return ("系统时区：不是 ZoneCloak 为 VPN 出口设定的时区，而所有应用看到的都是系统时区。",
                    "System zone: it is not the zone ZoneCloak set for the VPN exit, and every app sees the system zone.")
        case .envZoneNoTarget:
            return ("系统时区：ZoneCloak 还没有为 VPN 出口设定时区，无从比较。",
                    "System zone: ZoneCloak has not set a zone for the VPN exit yet, so there is nothing to compare it with.")
        case .envZoneLinkUnusual:
            return ("系统时区：/etc/localtime 不是指向时区库的标准链接，读不出系统时区。",
                    "System zone: /etc/localtime is not the standard link into the zone database, so the system zone cannot be read.")
        case .envAdviceSetSystemZone:
            return ("ZoneCloak 的系统助手会把系统时区设成出口所在的时区，被别的程序改掉时会再设回来。这一项一直不变的话，“概览”会说明卡在哪里。",
                    "ZoneCloak's system helper sets the system zone to the exit's zone, and sets it again when something else changes it. If this line stays, the Overview says what holds it up.")
        case .envAdviceChooseZone:
            return ("VPN 出口确认之后，ZoneCloak 的系统助手会把系统时区设成它所在的时区；“概览”会说明还在等什么。",
                    "Once the VPN exit is confirmed, ZoneCloak's system helper sets the system zone to its zone; the Overview says what it is waiting for.")

        case .envCityNone:
            return ("所选城市：在系统偏好里记城市的已知位置都没有找到它（较新的系统也可能存在别处）。",
                    "Selected city: none was found where the system preferences have kept it (newer systems may keep it elsewhere).")
        case .envCityOther:
            return ("所选城市：系统偏好里记下的城市不在应用应当看到的那个时区。应用不需要任何授权就能读到这个城市和它的经纬度。",
                    "Selected city: the city kept in the system preferences is not in the zone apps are meant to see. Apps can read that city and its coordinates without asking for anything.")
        case .envCityUnreadable:
            return ("所选城市：系统偏好里记着城市，但看不出它属于哪个时区。应用不需要任何授权就能读到它。",
                    "Selected city: the system preferences keep a city, but its zone cannot be told. Apps can read it without asking for anything.")
        case .envCitySame:
            return ("所选城市：系统偏好里记下的城市在应用应当看到的那个时区里。", "Selected city: the city kept in the system preferences is in the zone apps are meant to see.")
        case .envAdviceCity:
            return ("ZoneCloak 的系统助手会删掉系统记下的城市（“概览”里的隐私修正之一）。之后仍报这一项的话：系统设置 > 通用 > 日期与时间，关掉自动设定时区，在“最近的城市”里选一个 VPN 所在地的城市，再检查一次。",
                    "ZoneCloak's system helper removes the stored city (one of the privacy fixes on the Overview). If this is still reported after that: System Settings > General > Date & Time, turn off automatic time zone, pick a city where the VPN exits under Closest City, and check again.")

        case .envAdviceCityUnreadable:
            return ("系统设置 > 通用 > 日期与时间：确认“最近的城市”是 VPN 所在地的城市。较新的系统用地图编号记下城市，从这里读不出是哪里，所以改完这一项也不会变成“正常”。",
                    "System Settings > General > Date & Time: make sure Closest City is a city where the VPN exits. Newer systems keep the city as a map identifier, which cannot be read here, so this line stays as it is after the change.")
        case .envLocationOn:
            return ("定位服务：开着。获得授权的应用能拿到这台 Mac 的真实位置，与 VPN 无关。", "Location Services: on. Apps you have allowed get this Mac's real location, whatever the VPN does.")
        case .envLocationOff: return ("定位服务：关着。", "Location Services: off.")
        case .envLocationUnknown: return ("定位服务：读不到它的状态。", "Location Services: its state could not be read.")
        case .envAdviceLocation:
            return ("系统设置 > 隐私与安全性 > 定位服务，关掉最上面的开关（“查找”将无法定位这台 Mac）。",
                    "System Settings > Privacy & Security > Location Services: turn off the switch at the top (Find My can then no longer locate this Mac).")

        case .envAutomaticZoneMoot:
            return ("自动设定时区：定位服务关着，它改不了时区。", "Automatic time zone: with Location Services off it cannot change the zone.")
        case .envAutomaticZoneOn:
            return ("自动设定时区：开着。系统会按真实位置把时区改回去。", "Automatic time zone: on. The system sets the zone back to the real location.")
        case .envAutomaticZoneOff: return ("自动设定时区：关着。", "Automatic time zone: off.")
        case .envAutomaticZoneOldRecord:
            return ("自动设定时区：普通程序读不到现在的设置；能读到的只有一份旧记录，它和实际设置不一定一致。",
                    "Automatic time zone: an ordinary program cannot read the current setting; what can be read is an old record, which does not always match it.")
        case .envAutomaticZoneUnknown: return ("自动设定时区：读不到它的状态。", "Automatic time zone: its state could not be read.")
        case .envAdviceAutomaticZone:
            return ("系统设置 > 通用 > 日期与时间，关掉自动设定时区；关掉定位服务也能让它失效。",
                    "System Settings > General > Date & Time: turn off automatic time zone; turning off Location Services also stops it.")

        case .envComputerNamePersonal:
            return ("电脑名称：看起来带着人名。同一网络里的设备、隔空投送和应用都能看到它。",
                    "Computer name: it seems to carry a person's name. Devices on the same network, AirDrop and apps can all see it.")
        case .envComputerNameGeneric: return ("电脑名称：没有看出人名。", "Computer name: no person's name was found in it.")
        case .envComputerNameUnknown: return ("电脑名称：读不到。", "Computer name: it could not be read.")
        case .envAdviceComputerName:
            return ("系统设置 > 通用 > 关于本机，把名称改成通用的（例如 MacBook）；系统设置 > 通用 > 共享 里的“本地主机名”也一并改掉。",
                    "System Settings > General > About: give it a generic name (MacBook, say); change the Local hostname under General > Sharing as well.")

        case .envSIPOn: return ("系统完整性保护（SIP）：开着。", "System Integrity Protection: on.")
        case .envSIPOff: return ("系统完整性保护（SIP）：关着。", "System Integrity Protection: off.")
        case .envSIPUnknown:
            return ("系统完整性保护（SIP）：读不到，或只开了一部分。", "System Integrity Protection: unreadable, or only partly on.")

        case .wEnvSection: return ("环境检查", "Environment Check")
        case .wEnvAbout:
            return ("只读检查：不需要管理员权限，不向外发出任何请求。看的是这台 Mac 让其他应用看到的东西：流量走不走 VPN、IPv6 与 DNS、系统时区、系统记下的城市、定位服务、电脑名称。报告只写结论，不含时区名、城市和地址。",
                    "A read-only check: it needs no administrator rights and sends nothing out of this Mac. It looks at what this Mac shows other apps: whether traffic goes through the VPN, IPv6 and DNS, the system zone, the city the system keeps, Location Services, the computer's name. The report holds conclusions only: no zone names, cities or addresses.")
        case .wEnvRun: return ("检查环境", "Check Environment")
        case .wEnvRunning: return ("正在检查…", "Checking…")
        case .wEnvNothingFound: return ("没有发现问题。", "Nothing to fix was found.")
        case .wEnvFound: return ("问题 {problems} 个，需要注意 {attention} 处。", "Problems: {problems} · To look at: {attention}")
        case .wEnvUnavailable: return ("环境检查没有完成：{reason}", "The environment check did not finish: {reason}")
        case .wLimitsBanner:
            return ("0.2 版的局限：只有经 ZoneCloak 启动的应用带着目标时区，从程序坞、访达或链接打开的先用系统时区；应用自己也能看出时区被改过。0.3.0 之前，最稳妥的是手动把系统时区设成 VPN 所在地，并关掉自动设定时区和定位服务。“环境检查”会逐项核对。",
                    "Limits of version 0.2: only apps started by ZoneCloak get the target zone; apps opened from the Dock, Finder or a link start with the system zone, and an app can tell that its zone was changed. Until 0.3.0 the safe course is to set the system zone to the VPN's location by hand and to turn off automatic time zone and Location Services. The environment check goes through these one by one.")
        case .wLimitsCheck: return ("检查环境", "Check Environment")
        case .cliEnvironmentUnavailable:
            return ("环境检查没有在规定时间内完成。", "The environment check did not finish in time.")
        default: return protection(key)
        }
    }

    /// The 0.3.0 window and menu: how the protection stands, why, what to do, the exit and the
    /// client. Nothing here names a zone, a city, a node or an address: the window fills in only
    /// app names and the zone the helper set.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func protection(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .hlConnectingTitle: return ("正在等待系统助手", "Waiting for the system helper")
        case .hlConnectingText: return ("ZoneCloak 刚刚启动，系统助手还没有应答。", "ZoneCloak has just started; the system helper has not answered yet.")
        case .hlOffTitle: return ("保护已关闭", "Protection is off")
        case .hlOffText:
            return ("无论 VPN 状态如何，受保护的应用都不会被冻结。重新开启保护需要管理员批准。",
                    "The protected apps are not frozen, whatever the VPN does. Switching protection on needs an administrator.")
        case .hlAgentTitle: return ("受保护的应用已被 ZoneCloak 冻结", "The protected apps are frozen by ZoneCloak")
        case .hlAgentText:
            return ("系统助手已有一段时间没有应答，ZoneCloak 自己暂停了受保护的应用。等系统助手重新应答、一切检查无误后，它们会继续运行。要让它们马上继续：在“登录项”里重新允许系统助手；或者运行“设置”页上的卸载命令。",
                    "The system helper has not answered for a while, so ZoneCloak has paused the protected apps itself. They go on once the helper answers again and everything is in order. To let them go on now: allow the system helper again in Login Items, or run the uninstall command from the Settings page.")
        case .hlNotInstalledTitle: return ("ZoneCloak 还没有安装", "ZoneCloak is not installed")
        case .hlNotInstalledText:
            return ("这一份 ZoneCloak 没有系统助手（例如是从下载的压缩包直接打开的），所以它不能改时区，也不能冻结应用。请在“终端”里运行下面的安装命令（不要加 sudo）。装好之后，这一份会自己退出，装好的 ZoneCloak 会打开它的窗口。",
                    "This copy of ZoneCloak has no system helper (it was opened from the downloaded archive, for example), so it can neither set the time zone nor freeze apps. Run the install command below in Terminal (without sudo). Once ZoneCloak is installed, this copy quits by itself and the installed ZoneCloak opens its window.")
        case .hlNotInstalledTextNoCommand:
            return ("这一份 ZoneCloak 没有系统助手（例如是从下载的压缩包直接打开的），所以它不能改时区，也不能冻结应用。请按下面说的安装。",
                    "This copy of ZoneCloak has no system helper (it was opened from the downloaded archive, for example), so it can neither set the time zone nor freeze apps. Install it as described below.")
        case .hlHelperSilentTitle: return ("系统助手没有应答", "The system helper does not answer")
        case .hlHelperSilentText:
            return ("在它重新应答之前，时区不会跟随出口，保护也无法开关。请按下面说的在“登录项”里允许它。",
                    "Until it answers again, the time zone does not follow the exit and protection cannot be switched. Allow it in Login Items as described below.")
        case .hlSessionEndingTitle: return ("正在注销、重启或关机", "Logging out, restarting or shutting down")
        case .hlSessionEndingText:
            return ("最多 3 分钟内受保护的应用不会被冻结，好让它们正常退出。注销被取消时，3 分钟后保护自动恢复。",
                    "For up to three minutes the protected apps are not frozen, so that they can quit normally. If the logout was cancelled, protection comes back after those three minutes.")
        case .hlNothingTitle: return ("还没有受保护的应用", "No app is protected yet")
        case .hlNothingText:
            return ("把不能暴露你所在位置的应用加进来：只要 VPN 出口没有核实，ZoneCloak 就会冻结它们。",
                    "Add the apps that must not show where you are: ZoneCloak freezes them whenever the VPN exit is not verified.")
        case .hlFrozenTitle: return ("受保护的应用已冻结", "The protected apps are frozen")
        case .hlFrozenText:
            return ("它们只是被暂停，没有退出：窗口保持原样，等下面列出的问题都解决后，会从暂停的地方继续运行。",
                    "They are paused, not quit: their windows stay as they are, and they go on where they stopped once everything below is in order.")
        case .hlThawingTitle: return ("受保护的应用马上恢复运行", "The protected apps go on in a moment")
        case .hlThawingText:
            return ("一切已恢复正常；ZoneCloak 再观察几秒，确认无误后让它们继续运行。",
                    "Everything is in order again; ZoneCloak waits a few seconds to be sure before it lets them go on.")
        case .hlProtectedTitle: return ("已受保护", "Protected")
        case .hlProtectedText:
            return ("受保护的应用正在运行，ZoneCloak 检查的各项都正常：流量经过 VPN，系统时区就是 VPN 出口所在的时区。",
                    "The protected apps are running, and everything ZoneCloak checks is in order: traffic goes through the VPN, and the system time zone is that of the VPN exit.")

        case .reasonsTitle: return ("尚未就绪的地方", "What is not in order")
        case .kindNetwork: return ("网络", "Network")
        case .kindClient: return ("VPN 客户端", "VPN client")
        case .kindExit: return ("VPN 出口", "VPN exit")
        case .kindZone: return ("时区", "Time zone")
        case .kindSystemSetting: return ("系统设置", "System settings")
        case .kindAgent: return ("ZoneCloak 本身", "ZoneCloak itself")
        case .kindPower: return ("睡眠与唤醒", "Sleep and wake")
        case .rOffline: return ("这台 Mac 没有去往互联网的路由。", "This Mac has no route to the internet.")
        case .rNoTunnel: return ("去往互联网的流量没有经过 VPN 隧道。", "Traffic to the internet does not go through a VPN tunnel.")
        case .rProxyOnly:
            return ("只设了系统代理：不遵从它的应用会直接连上互联网。", "Only the system proxy is set: apps that ignore it reach the internet directly.")
        case .rProxyNotListening:
            return ("系统代理指向这台 Mac 上的一个端口，那里却没有程序在监听。", "The system proxy points at a port on this Mac where nothing listens.")
        case .rAutomaticProxy:
            return ("系统代理是自动配置的，看不出哪些连接经过它。", "The system proxy is configured automatically, so which connections it carries cannot be told.")
        case .rRouteUnknown: return ("看不出去往互联网的流量走哪块网卡。", "Which interface traffic to the internet uses cannot be told.")
        case .rIPv6OutsideTunnel: return ("去往互联网的 IPv6 流量绕开了 VPN。", "IPv6 traffic to the internet goes around the VPN.")
        case .rIPv6Unknown: return ("看不出 IPv6 流量走哪块网卡。", "Which interface IPv6 traffic uses cannot be told.")
        case .rDNSOutsideTunnel: return ("DNS 查询绕开了 VPN。", "DNS lookups go around the VPN.")
        case .rDNSUnknown:
            return ("看不出 DNS 查询去了哪里：回答它们的是这台 Mac 上的一个程序，无法确认它经 VPN 转发查询。",
                    "Where DNS lookups go cannot be told: a program on this Mac answers them, and it is not known to send them through the VPN.")
        case .rClientNotGlobal:
            return ("VPN 客户端不是经节点的全局模式：有些连接可能直接出去。", "The VPN client is not in global mode with a node: some connections may go out directly.")
        case .rClientTunOff:
            return ("VPN 客户端的 TUN 模式关着：只有遵从系统代理的应用会经过它。", "The VPN client's TUN mode is off: only apps that follow the system proxy reach it.")
        case .rExitUnconfirmed:
            return ("自 ZoneCloak 启动、这台 Mac 唤醒或网络变化以来，VPN 出口还没有确认。",
                    "The VPN exit has not been confirmed since ZoneCloak started, this Mac woke or the network changed.")
        case .rExitDirect: return ("出口就是这个网络自己的：流量没有经过 VPN 就出去了。", "The exit is this network's own: traffic leaves without the VPN.")
        case .rExitUnstable: return ("出口在不同地区之间来回变化。", "The exit keeps changing between regions.")
        case .rExitStoppedFollowing: return ("出口所在地区变化太频繁，已停止跟随。", "Following the exit stopped after its region changed too often.")
        case .rZoneMismatch: return ("系统时区不是为出口接受的时区。", "The system time zone is not the zone accepted for the exit.")
        case .rZoneChanging:
            return ("系统时区正在更改；这期间应用被暂停，免得它们看到更改的过程。",
                    "The system time zone is being changed; the apps are paused meanwhile so that they do not see it happen.")
        case .rAutomaticZoneOn: return ("“自动设定时区”开着：系统会把时区改回真实的。", "“Set time zone automatically” is on: the system would set the real zone back.")
        case .rAutomaticZoneUnreadable: return ("读不到“自动设定时区”是否开着。", "Whether “Set time zone automatically” is on could not be read.")
        case .rLocationServicesOn: return ("定位服务开着：应用可以询问这台 Mac 在哪里。", "Location Services are on: apps can ask where this Mac is.")
        case .rLocationServicesUnreadable: return ("读不到定位服务是否开着。", "Whether Location Services are on could not be read.")
        case .rAgentSilent:
            return ("ZoneCloak 没有按时向系统助手报告：没有人在看着出口。", "ZoneCloak has not reported to the system helper in time: nobody is watching the exit.")
        case .rAgentNotRegistered:
            return ("正在和系统助手通信的 ZoneCloak 不是安装程序记录的那一份。", "The ZoneCloak talking to the system helper is not the copy the installer recorded.")
        case .rSleeping: return ("这台 Mac 正要进入睡眠。", "This Mac is going to sleep.")
        case .rWakeUnverified: return ("这台 Mac 刚刚唤醒，之后还没有确认过出口。", "This Mac woke up, and the exit has not been confirmed since.")

        case .todoTitle: return ("需要你处理的事", "What to do")
        case .adYourClient: return ("VPN 客户端", "Your VPN client")
        case .adHelperTitle: return ("在“登录项”里允许系统助手", "Allow the system helper in Login Items")
        case .adHelperText:
            return ("系统助手没有应答。请在 系统设置 > 通用 > 登录项与扩展 的“允许在后台”里打开 ZoneCloak 的助手（它可能显示为 dev.lumen.helper，开发者未知）。",
                    "The system helper does not answer. In System Settings > General > Login Items & Extensions, turn on ZoneCloak's helper under Allow in the Background (it may be listed as dev.lumen.helper, from an unknown developer).")
        case .adAgentTitle: return ("在“登录项”里允许 ZoneCloak", "Allow ZoneCloak in Login Items")
        case .adAgentText:
            return ("ZoneCloak 没有作为安装时设置的登录项运行。没有它，登录后就没有人测量 VPN 出口，受保护的应用会一直冻结。请在“允许在后台”里打开 ZoneCloak。",
                    "ZoneCloak is not running as the login item the installer set up. Without it nobody measures the VPN exit after you log in, and the protected apps stay frozen. Turn on ZoneCloak under Allow in the Background.")
        case .adJobNotRunningTitle: return ("让 ZoneCloak 的后台任务重新运行", "Get ZoneCloak's background job running again")
        case .adJobNotRunningText:
            return ("让 ZoneCloak 保持运行的后台任务没有在运行。请注销再登录；如果这一条还在，请重新运行安装命令。",
                    "The background job that keeps ZoneCloak running is not running. Log out and back in; if this stays, run the install command again.")
        case .adJobMissingTitle: return ("后台任务不见了", "ZoneCloak's background job is missing")
        case .adJobMissingText:
            return ("让 ZoneCloak 保持运行的后台任务不见了，登录后不会有东西启动 ZoneCloak。点一下就能把它恢复。",
                    "The background job that keeps ZoneCloak running is missing, so nothing starts ZoneCloak after you log in. One click puts it back.")
        case .adJobMissingTextInstall:
            return ("让 ZoneCloak 保持运行的后台任务不见了，登录后不会有东西启动 ZoneCloak。这一份不是装在“应用程序”里的 ZoneCloak，没法把它放回：请拷贝安装命令，粘贴到“终端”里运行，它会把后台任务装回来。",
                    "The background job that keeps ZoneCloak running is missing, so nothing starts ZoneCloak after you log in. This copy is not the ZoneCloak installed in Applications and cannot put it back: copy the install command and run it in Terminal; it puts the job back.")
        case .adJobMissingTextNoCommand:
            return ("让 ZoneCloak 保持运行的后台任务不见了，登录后不会有东西启动 ZoneCloak。这一份不是装在“应用程序”里的 ZoneCloak，没法把它放回：请在“终端”里运行随这个版本一起发布的 install.sh，或者用发布页上给出的命令安装一个正式版本。",
                    "The background job that keeps ZoneCloak running is missing, so nothing starts ZoneCloak after you log in. This copy is not the ZoneCloak installed in Applications and cannot put it back: run the install.sh published with this build in Terminal, or install a release with the command on the releases page.")
        case .adReinstallTitle: return ("重新安装 ZoneCloak", "Install ZoneCloak again")
        case .adReinstallText:
            return ("正在和系统助手通信的 ZoneCloak 不是安装程序记录的那一份，所以它的测量结果不被采纳。请用发布页上的命令重新安装。",
                    "The ZoneCloak talking to the system helper is not the copy the installer recorded, so its measurements are not taken. Install it again with the command on the releases page.")
        case .adConnectTitle: return ("连接 VPN", "Connect the VPN")
        case .adConnectText:
            return ("{client}：流量没有经过 VPN（出口是这台 Mac 自己的网络，或者系统代理指向的客户端没有在运行）。请打开客户端并连接，开启 TUN 模式和全局模式。",
                    "{client}: traffic does not go through the VPN (the exit is this Mac's own network, or the system proxy points at a client that is not running). Open the client and connect, with TUN mode and global mode on.")
        case .adDNSTitle: return ("让 DNS 查询也经过 VPN", "Send DNS queries through the VPN")
        case .adDNSText:
            return ("{client}：DNS 查询没有确定经过 VPN。通常的办法：在“系统设置 > 网络 > Wi‑Fi（或以太网）> 详细信息… > DNS”里手动填一个公共 DNS 服务器（客户端的 TUN 会把它劫持到隧道里），或打开客户端里设置系统 DNS 的选项。这台 Mac 上的程序回答 DNS 时，它必须用假 IP（fake-ip）模式；路由器的地址总是直接走 Wi‑Fi。",
                    "{client}: DNS queries are not known to go through the VPN. The usual fix: in System Settings > Network > Wi‑Fi (or Ethernet) > Details… > DNS, enter a public DNS server by hand (the client's TUN takes it into the tunnel), or turn on the client's option that sets the system DNS. When a program on this Mac answers DNS, it has to be in fake-IP mode; the router's address is always reached straight over Wi‑Fi.")
        case .adIPv6Title: return ("让 IPv6 流量也经过 VPN", "Send IPv6 traffic through the VPN")
        case .adIPv6Text:
            return ("{client}：IPv6 流量走在隧道之外，而 ZoneCloak 在这个网络上没能关掉 IPv6。请在客户端的 TUN 设置里开启 IPv6。",
                    "{client}: IPv6 traffic leaves outside the tunnel, and ZoneCloak could not turn IPv6 off on this network. Turn on IPv6 in the client's TUN settings.")
        case .adTUNTitle: return ("在 VPN 客户端里打开 TUN 模式", "Turn on TUN mode in the VPN client")
        case .adTUNText:
            return ("{client}：打开 TUN 模式（也叫增强模式、虚拟网卡），让所有应用的流量都进入隧道。",
                    "{client}: turn on TUN mode (also called enhanced mode or virtual interface), so that the traffic of every app enters the tunnel.")
        // For a client whose TUN is off while a tunnel holds the route: it is read because the
        // system proxy points at it beside another VPN, and turning that proxy off sets it aside.
        case .adTUNBesideText:
            return ("{client}：它的 TUN 模式关着，而这台 Mac 的流量走的是另一个 VPN 的隧道，所以遵从系统代理的应用经这个客户端出去，其余的经那条隧道出去。请打开它的 TUN 模式（也叫增强模式、虚拟网卡），或者关掉指向它的系统代理（在客户端里，或在“系统设置 > 网络 > Wi‑Fi（或以太网）> 详细信息… > 代理”里），让所有流量走同一个出口。",
                    "{client}: its TUN mode is off while another VPN's tunnel carries this Mac's traffic, so apps that follow the system proxy leave through this client and everything else through that tunnel. Turn on its TUN mode (also called enhanced mode or virtual interface), or turn off the system proxy that points at it (in the client, or in System Settings > Network > Wi‑Fi (or Ethernet) > Details… > Proxies), so that everything leaves by one exit.")
        case .adGlobalTitle: return ("把 VPN 客户端切到全局模式", "Switch the VPN client to global mode")
        case .adGlobalText:
            return ("{client}：切到全局模式并选一个节点（不要选 DIRECT），让每个连接都经过 VPN。",
                    "{client}: switch to global mode with a node (not DIRECT), so that every connection goes through the VPN.")
        case .adFakeIPTitle: return ("在 VPN 客户端里打开假 IP（fake-ip）DNS", "Turn on fake-IP DNS in the VPN client")
        case .adFakeIPText:
            return ("{client}：回答这台 Mac 的 DNS 的程序给出的是真实地址，所以它自己去查域名，查询可能在 VPN 之外发出。请在客户端里把 DNS 设为假 IP（fake-ip）模式；或者在“系统设置 > 网络”里把 DNS 改成一个手动填写的公共 DNS 服务器，由客户端的 TUN 劫持。",
                    "{client}: the program answering DNS on this Mac gives real addresses, so it looks names up itself, and the lookups may leave outside the VPN. Set the client's DNS to fake-IP mode, or set the DNS in System Settings > Network to a public server entered by hand, which the client's TUN takes into the tunnel.")
        case .adNodeTitle: return ("在 VPN 客户端里固定一个节点", "Choose one node in the VPN client")
        case .adNodeText:
            return ("{client}：出口一直在变：在不同地区之间来回变化，或者每次检测时地址都不一样。请固定选一个节点，不要用按速度选择或分摊负载的节点组。",
                    "{client}: the exit keeps changing: between regions, or its address at every check. Choose one node rather than a group that picks by speed or spreads the load.")
        case .adInstallTitle: return ("安装 ZoneCloak", "Install ZoneCloak")
        case .adInstallText:
            return ("拷贝安装命令，粘贴到“终端”里运行（不要加 sudo，安装器会自己询问一次密码）。不用先退出这一份：装好之后它会自己退出，装好的 ZoneCloak 会打开它的窗口。",
                    "Copy the install command and run it in Terminal (without sudo: the installer asks for your password once itself). There is no need to quit this copy first: once ZoneCloak is installed, it quits by itself and the installed ZoneCloak opens its window.")
        case .adInstallTextNoCommand:
            return ("这个版本在这里没有可显示的安装命令：它不是正式发布的版本，或者没有注明发布位置。请在“终端”里运行随这个版本一起发布的 install.sh（不要加 sudo，它会自己询问一次密码），或者用发布页上给出的命令安装一个正式版本。装好之后，这一份会自己退出，装好的 ZoneCloak 会打开它的窗口。",
                    "This build has no install command to show here: it is not a release, or it does not say where it was published. Run the install.sh published with this build in Terminal (without sudo: it asks for your password once itself), or install a release with the command on the releases page. Once ZoneCloak is installed, this copy quits by itself and the installed ZoneCloak opens its window.")
        case .adNotTakenTitle: return ("换一个其他地区的节点", "Choose a node in another region")
        case .adNotTakenText:
            return ("{client}：系统助手两次都没有接受测得的出口。最常见的原因：出口在这台 Mac 原来的时区里，又看不出检测经过了节点，助手无法把它和本地网络区分开。请换一个其他地区的节点；能读到客户端的连接列表时，同一时区的出口也能核实。",
                    "{client}: the system helper did not take the measured exit, twice. The usual reason: the exit is in this Mac's own time zone and nothing showed that the check went through a node, so the helper cannot tell it from this network. Choose a node in another region; when ZoneCloak can read the client's connection list, an exit in the same zone can be verified as well.")
        case .adZoneGuardTitle: return ("让系统不再改回时区", "Stop the system from setting the zone back")
        case .adZoneGuardText:
            return ("有程序一再把系统时区改回去，ZoneCloak 暂停改回，最多 10 分钟后再试。请在“系统设置 > 通用 > 日期与时间”里关闭“自动设定时区”（并关闭定位服务），也不要手动改时区。",
                    "Something keeps setting the system time zone back, so ZoneCloak waits before setting it again, at most ten minutes. Turn off “Set time zone automatically” in System Settings > General > Date & Time (and turn off Location Services), and do not change the zone by hand.")
        case .adAnotherTitle: return ("换一个节点", "Choose another node")
        case .adAnotherText:
            return ("{client}：这个出口没能定位：几个定位服务对它在哪个时区说法不一（一小时内不再为它查询，除非你点“立即检查”），或者经这个节点联系不上它们。请换一个节点；“立即检查”会再问一次。手动设定时区不能让受保护的应用继续：它们只在测得的出口核实后运行。",
                    "{client}: this exit could not be located: the location services did not agree on its zone (it is not looked up again for an hour unless you press Check Now), or could not be reached through this node. Choose another node; Check Now asks them again. Setting the zone by hand does not let the protected apps run: they run only once a measured exit is verified.")
        case .adFollowTitle: return ("让 ZoneCloak 重新跟随出口", "Let ZoneCloak follow the exit again")
        case .adFollowText:
            return ("一小时内出口所在地区变化了不止一次，跟随已停止。管理员可以让 ZoneCloak 重新跟随出口。",
                    "Following stopped after the exit's region changed more than once within an hour. An administrator can let ZoneCloak follow the exit again.")
        case .adLocationTitle: return ("关闭定位服务", "Turn off Location Services")
        case .adLocationText:
            return ("定位服务开着：获得授权的应用能知道这台 Mac 的真实位置，与 VPN 无关。请在 系统设置 > 隐私与安全性 > 定位服务 里关掉它（之后“查找”将无法定位这台 Mac）。",
                    "Location Services are on: apps you allowed can learn where this Mac really is, whatever the VPN does. Turn them off in System Settings > Privacy & Security > Location Services (Find My can then no longer locate this Mac).")
        case .adRestartTitle: return ("重启 {apps}", "Restart {apps}")
        case .adRestartText:
            return ("它们还带着启动时的时区：它们的运行环境只读一次时区，或者时区改变时它们已经在运行。重启一次，它们就会重新读取时区。",
                    "They keep the time zone they started with: their runtime reads it only once, or they were already running when the zone changed. One restart makes them read the zone anew.")
        case .btnOpenLoginItems: return ("打开登录项", "Open Login Items")
        case .btnOpenLocation: return ("打开定位服务", "Open Location Services")
        case .btnOpenApp: return ("打开 {app}", "Open {app}")
        case .btnFollowAgain: return ("重新跟随出口…", "Follow the Exit Again…")
        case .btnRestartApps: return ("重启…", "Restart…")
        case .btnCheckNow: return ("立即检查", "Check Now")
        case .btnCheckAgain: return ("再检查一次", "Check Again")
        case .btnRestoreAgentJob: return ("恢复后台任务", "Restore Background Job")
        case .btnCopyInstallCommand: return ("拷贝安装命令", "Copy the Install Command")
        case .btnApplyFix: return ("应用…", "Apply…")
        case .btnRemoveApp: return ("移除…", "Remove…")
        case .btnAddApp: return ("添加…", "Add…")
        case .btnCopyCommand: return ("拷贝命令", "Copy the Command")
        case .btnOpenTerminal: return ("打开“终端”", "Open Terminal")
        case .btnOpenOverview: return ("打开“概览”", "Open the Overview")
        case .btnGotIt: return ("知道了", "Got It")
        case .btnTurnOn: return ("开启…", "Turn On…")
        case .btnSwitchOff: return ("关闭保护", "Switch Off")
        case .btnSwitchOffEllipsis: return ("关闭保护…", "Switch Protection Off…")
        case .btnSetByHand: return ("手动设定", "Set by Hand")

        case .exitTitle: return ("VPN 出口", "VPN exit")
        case .exitZoneLabel: return ("出口时区", "Exit zone")
        case .exitStateLabel: return ("状态", "State")
        case .exitEvidenceLabel: return ("证据", "Evidence")
        case .exConfirmed: return ("已确认，稳定", "Confirmed and stable")
        case .exManual: return ("时区由管理员手动设定", "Zone set by hand by an administrator")
        case .exChecking: return ("尚未确认：正在检查", "Not confirmed yet: being checked")
        case .exNotChecked: return ("尚未检查：先处理上面列出的问题", "Not checked: the items above come first")
        case .exUnreachable: return ("尚未确认：检查请求没有成功", "Not confirmed: the checks did not get through")
        case .exNoAgreement: return ("尚未确认：几个定位服务给出的时区不一致", "Not confirmed: the location services did not agree on a zone")
        case .exMoved: return ("尚未确认：检查期间出口地址变了", "Not confirmed: the exit address changed during the check")
        case .exNotAccepted: return ("已测得，但系统助手没有接受", "Measured, but not accepted by the system helper")
        case .exDirect: return ("就是这个网络自己的出口：流量没有经过 VPN", "This network's own: traffic leaves without the VPN")
        case .exUnstable: return ("不稳定：在不同地区之间来回变化", "Unstable: it alternates between regions")
        case .exStopped: return ("已停止跟随：一小时内地区变化太频繁", "Following stopped: the region changed too often within an hour")
        case .exHelperSilent: return ("ZoneCloak 已测得；系统助手没有应答", "Measured by ZoneCloak; the system helper does not answer")
        case .evThroughNode: return ("检查请求经过了 VPN 客户端的节点", "The check went through a node of the VPN client")
        case .evUnverified: return ("未核实：VPN 客户端的接口无法说明", "Not verified: the VPN client's interface could not tell")
        case .evDirect: return ("VPN 客户端显示检查请求是直连出去的", "The VPN client listed the check as going out directly")

        case .clientTitle: return ("VPN 客户端", "VPN client")
        case .clientNameLabel: return ("客户端", "Client")
        case .clientInterfaceLabel: return ("控制接口", "Interface")
        case .clientFakeIPLabel: return ("假 IP DNS", "Fake-IP DNS")
        case .clNone: return ("没有认出", "None recognised")
        case .clNotRead: return ("尚未读取", "Not read yet")
        case .clNoInterface: return ("没有 ZoneCloak 能读的接口", "None that ZoneCloak can read")
        case .clLocked: return ("已上锁：需要 ZoneCloak 读不到的密钥", "Locked: it needs a secret ZoneCloak cannot read")
        case .clConflicting: return ("有多个接口应答，且说法不一", "Several answered and disagree")
        case .clRead: return ("已读取：{mode}，{tun}", "Read: {mode}, {tun}")
        case .clOtherClash: return ("Clash 兼容内核", "a Clash-compatible core")
        case .modeGlobal: return ("全局模式", "global mode")
        case .modeGlobalDirect: return ("全局模式，但终点是 DIRECT", "global mode ending at DIRECT")
        case .modeRule: return ("规则模式", "rule mode")
        case .modeDirect: return ("直连模式", "direct mode")
        case .modeUnknown: return ("ZoneCloak 不认识的模式", "a mode ZoneCloak does not know")
        case .tunOn: return ("TUN 开", "TUN on")
        case .tunOff: return ("TUN 关", "TUN off")
        case .tunUnsaid: return ("未报告 TUN", "TUN not reported")
        case .fakeYes: return ("是：域名在 VPN 内部应答", "Yes: names are answered inside the VPN")
        case .fakeNo: return ("否：域名以真实地址应答", "No: names are answered with real addresses")
        case .fakeUnknown: return ("未知", "Not known")
        default: return protectionPages(key)
        }
    }

    /// The 0.3.0 window, continued: the fixes, what cannot be hidden, the helper's self-test, the
    /// pages' own texts, the questions and answers, the notes about the move from 0.2, the menu.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func protectionPages(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .fixesTitle: return ("隐私修正", "Privacy fixes")
        case .fxLocation: return ("关闭定位服务", "Location Services off")
        case .fxAutoZone: return ("关闭自动设定时区（不再执行）", "Automatic time zone off (no longer done)")
        case .fxCity: return ("删除系统记下的城市", "Stored city removed")
        case .fxIPv6: return ("在 Wi‑Fi 和以太网上关闭 IPv6", "IPv6 off on Wi‑Fi and Ethernet")
        case .fxName: return ("通用的电脑名称", "Generic computer name")
        case .fxRegion: return ("地区格式跟随出口", "Region format follows the exit")
        case .fxIpconfig: return ("ipconfig 不显示 Wi‑Fi 名称", "Wi‑Fi name kept out of ipconfig")
        case .fsApplied: return ("已完成", "Done")
        case .fsPending: return ("等待中", "Waiting")
        case .fsCannot: return ("此 Mac 上做不到", "Not possible here")
        case .fsNotWanted: return ("未使用", "Not used")
        case .fsNotNeeded: return ("现在不需要", "Not needed now")
        case .fdLocation: return ("应用无法询问这台 Mac 在哪里（“查找”也无法定位它）。", "Apps cannot ask where this Mac is (Find My cannot locate it either).")
        case .fdAutoZone: return ("早先的版本关掉了它；卸载 ZoneCloak 时会恢复。", "An earlier version turned it off; it is put back when ZoneCloak is uninstalled.")
        case .fdCity: return ("应用再也读不到系统记下的城市。", "Apps can no longer read the city the system had kept.")
        case .fdIPv6:
            return ("在物理网卡会带上运营商地址时关闭；遇到没有 IPv4 的网络会立即恢复。",
                    "Off on physical interfaces while they would carry your provider's address; it comes back at once on a network without IPv4.")
        case .fdName: return ("电脑名称、本地主机名和主机名都只写型号，不带你的名字。", "The computer name, local host name and host name name the model, not you.")
        case .fdRegion:
            return ("数字和日期格式、单位、每周第一天，以及首选语言所标的地区，都按出口所在国家；语言保持不变。",
                    "Number and date formats, units, the first day of the week and the region your preferred languages name are those of the exit's country; your language stays.")
        case .fdIpconfig: return ("ipconfig 不会说出这台 Mac 所连 Wi‑Fi 的名称。", "ipconfig does not name the Wi‑Fi network this Mac is on.")
        case .fpPending: return ("已要求执行，还没有完成。", "Asked for, and not done yet.")
        case .fpIPv6:
            return ("只在 Wi‑Fi 或以太网带有运营商的公网 IPv6 地址、而且网络有 IPv4 时执行；现在不是这种情况。",
                    "Done only while Wi‑Fi or Ethernet holds a public IPv6 address from the provider and the network has IPv4; that is not the case now.")
        case .fpRegion: return ("知道出口所在的国家后执行。", "Done once the exit's country is known.")
        case .fnIPv6NotNeeded:
            return ("这个网络没有给 Mac 分配公网 IPv6，流量无法从这条路绕开 VPN；一旦出现，ZoneCloak 会立刻关掉它。",
                    "This network gives the Mac no public IPv6 address of its own, so nothing can leave around the VPN that way. ZoneCloak turns IPv6 off as soon as one appears.")
        case .fnNotWanted: return ("没有要求执行。应用它需要管理员批准。", "Not asked for. Applying it needs an administrator.")
        case .fhLocation: return ("请在 系统设置 > 隐私与安全性 > 定位服务 里关掉。", "Turn them off in System Settings > Privacy & Security > Location Services.")
        case .fhAutoZone: return ("请在 系统设置 > 通用 > 日期与时间 里关掉。", "Turn it off in System Settings > General > Date & Time.")
        case .fhCity:
            return ("系统设置 > 通用 > 日期与时间：关掉“自动设定时区”，把“最近的城市”设成 VPN 出口所在的城市。",
                    "System Settings > General > Date & Time: turn off Set time zone automatically, and choose a city where the VPN exits as the closest city.")
        case .fhIPv6:
            return ("系统设置 > 网络 > Wi‑Fi（或以太网）> 详细信息… > TCP/IP：把“配置 IPv6”改成“仅本地链接”。",
                    "System Settings > Network > Wi‑Fi (or Ethernet) > Details… > TCP/IP: set Configure IPv6 to Link-local only.")
        case .fhName:
            return ("系统设置 > 通用 > 关于本机：改成通用的名称；通用 > 共享 里的“本地主机名”也一并改掉。",
                    "System Settings > General > About: give this Mac a generic name, and change the local host name under General > Sharing too.")
        case .fhRegion: return ("系统设置 > 通用 > 语言与地区：把地区改成 VPN 出口所在的地区。", "System Settings > General > Language & Region: choose the region of the VPN exit.")
        case .fhIpconfig: return ("系统设置里改不了；除非有程序打开它，否则它是关着的。", "System Settings cannot change it; it stays off unless a program turns it on.")

        case .chTitle: return ("这台 Mac 上藏不住的", "Cannot be hidden on this Mac")
        case .chAbout: return ("无论 ZoneCloak 怎么做，这台 Mac 都会让其他应用看到的：", "What this Mac shows other apps, whatever ZoneCloak does:")
        case .chWord: return ("说明", "Note")
        case .chHelperVisible:
            return ("任何应用都能看出装了一个系统助手并且在运行（它的后台项目和进程）。",
                    "Any app can see that a system helper is installed and running (its background item and its process).")
        case .chLinkChangeTime: return ("时区设置的修改时间会告诉应用时区最后一次是什么时候改的。", "The change time of the time zone setting tells apps when the zone last changed.")
        case .chPrebootStale:
            return ("启动卷（Preboot）上的一份时区副本仍是之前的时区；系统完整性保护不让系统助手改它。",
                    "A copy of the time zone on the startup volume (Preboot) still names an earlier zone; System Integrity Protection keeps it out of the helper's reach.")
        case .chUnifiedLog:
            return ("系统日志保留着早先条目的 UTC 偏移；卸载后，新条目又会带上真实的偏移。",
                    "The system log keeps the UTC offset of its earlier entries; after uninstalling, new entries carry the real offset again.")
        case .chCityKeysReturned: return ("被删除的城市记录又出现了。", "The stored city came back after it was removed.")
        case .chLocationStillOn: return ("这台 Mac 上无法关闭定位服务。", "Location Services could not be turned off on this Mac.")
        case .chWebContent:
            return ("某个受保护应用的网页内容在系统助手冻结不到的地方运行：应用冻结时它仍在运行。",
                    "Web content of a protected app runs where the helper cannot freeze it: it keeps running while the app is frozen.")

        case .stTitle: return ("系统助手自检", "Self-test of the system helper")
        case .stAbout:
            return ("只读：系统助手查看它在这台 Mac 上读得到什么（系统完整性保护、时区列表、谁在回答 DNS、Preboot 上的时区副本、定位服务、自动设定时区、ZoneCloak 的签名方式）。它不改动任何东西。",
                    "Read-only: the system helper looks at what it can read on this Mac (System Integrity Protection, the list of time zones, who answers DNS, the Preboot copy of the zone, Location Services, the automatic time zone, how ZoneCloak is signed). It changes nothing.")
        case .stRun: return ("运行自检", "Run the Self-check")
        case .stRunning: return ("正在检查…", "Checking…")
        case .stFailed: return ("自检没有结果：系统助手没有应答。", "The self-test gave no result: the system helper did not answer.")
        case .stPassed: return ("没有发现问题。", "Nothing to fix was found.")
        case .stFound: return ("需要注意 {count} 处。", "To look at: {count}")
        case .stSIP: return ("系统完整性保护", "System Integrity Protection")
        case .stZoneList: return ("系统的时区列表", "The system's list of time zones")
        case .stResolver: return ("谁在回答这台 Mac 的 DNS", "Who answers DNS on this Mac")
        case .stPreboot: return ("Preboot 上的时区副本", "The Preboot copy of the time zone")
        case .stLocation: return ("定位服务（由系统助手读取）", "Location Services, read by the helper")
        case .stAutoZone: return ("自动设定时区（由系统助手读取）", "Automatic time zone, read by the helper")
        case .stSigning: return ("ZoneCloak 的签名方式", "How ZoneCloak is signed")
        case .sdSIP:
            return ("它关着或只开了一部分：系统助手在这台 Mac 上能改的，和开着它的 Mac 上不一样。",
                    "It is off or only partly on: what the helper may change on this Mac is not what it may change on a Mac where it is on.")
        case .sdZoneList:
            return ("系统没有列出时区：系统助手会直接替换时区链接来设定时区。",
                    "The system did not list its time zones: the helper sets the zone by replacing the time zone link itself.")
        case .sdResolver:
            return ("回答 DNS 的是这台 Mac 上一个 ZoneCloak 认不出是 VPN 客户端的程序。它用假 IP 应答时没有问题（“概览”的客户端一栏会写明）；否则查询可能在 VPN 之外发出。",
                    "DNS is answered by a program on this Mac that ZoneCloak does not recognise as a VPN client. That is fine when it gives fake-IP answers (the Overview's client section says whether it does); otherwise lookups may leave outside the VPN.")
        case .sdPreboot:
            return ("这份副本读不到，或者仍是之前的时区；它列在“藏不住的”里。",
                    "The copy cannot be read, or names an earlier zone; it is listed under what cannot be hidden.")
        case .sdLocation: return ("系统助手读不到它；冻结判断改用 ZoneCloak 自己读到的。", "The helper cannot read it; the lock goes by what ZoneCloak reads instead.")
        case .sdAutoZone: return ("系统助手读不到它；定位服务关着时它不起作用。", "The helper cannot read it; with Location Services off it has no effect.")
        case .sdSigning:
            return ("这份 ZoneCloak 的签名方式不符合安装程序的要求：请重新安装。",
                    "This copy of ZoneCloak is not signed the way the installer requires: install it again.")
        case .svPass: return ("正常", "OK")
        case .svAttention: return ("注意", "Look")
        case .svFail: return ("问题", "Problem")
        case .svUnknown: return ("未知", "Unknown")

        case .appsSub3:
            return ("只要 VPN 出口没有核实，ZoneCloak 就冻结这些应用。修改这个列表都需要管理员批准。",
                    "The apps ZoneCloak freezes whenever the VPN exit is not verified. Every change to this list needs an administrator's approval.")
        case .appsProtectedTitle: return ("受保护的应用", "Protected apps")
        case .appsNone3:
            return ("还没有受保护的应用。把浏览器和其他不能暴露你位置的应用加进来。",
                    "No app is protected yet. Add the browsers and other apps that must not show where you are.")
        case .appsNotYet: return ("系统助手还没有应答：受保护的列表由它保存。", "The system helper has not answered yet: it keeps the protected list.")
        case .appsUnavailable:
            return ("系统助手没有应答：这是它最后给出的列表，在它重新应答之前无法修改。",
                    "The system helper does not answer: this is the last list it gave, and it cannot be changed until the helper answers again.")
        case .appsFreezeChildren: return ("一并冻结它启动的程序", "Also freeze programs it starts")
        case .appsFreezeChildrenDetail:
            // As `FreezeScope` decides: off, the app's own processes, the members of its coalition
            // (programs the app starts share it, a terminal's tools included) and the children
            // whose executable cannot be read; on, also every child outside a known coalition,
            // whatever it runs; a program under /usr, /bin or /sbin (a shell, ssh) is never
            // stopped, and the switch adds no program of the system at all.
            return ("关：冻结这个应用本身和系统算作它一部分的进程（通常已包括它启动的程序，例如在终端里运行的工具），以及它启动的、认不出来路的程序。开：系统没说明归属的、它启动的程序也一并冻结。这个开关从不冻结系统自带的程序（如 shell、ssh）。",
                    "Off: the app and the processes macOS counts as part of it are frozen, which normally includes the programs it starts, such as tools run in a terminal, and so is any program it starts that ZoneCloak cannot identify. On: the programs it starts are frozen too where macOS does not say which app they belong to. The switch never freezes macOS's own programs, such as a shell or ssh.")
        case .appsSwitchOffNeedsAdmin: return ("关掉开关需要管理员批准。", "Turning a switch off needs an administrator's approval.")
        case .appsRestartStatus: return ("重启后才会用上新时区", "restart it to pick up the zone")
        case .appsFull: return ("列表已满：系统助手最多接受 {count} 个应用。", "The list is full: the system helper takes {count} apps at most.")
        case .appsFootnote3:
            return ("ZoneCloak 保护“应用程序”文件夹、你自己的“应用程序”文件夹里的应用，以及 Apple 自带的应用（Safari、邮件……）。它从不冻结自己、VPN 客户端、访达和系统设置。",
                    "ZoneCloak protects apps in /Applications, in your own Applications folder and Apple's own apps (Safari, Mail…). It never freezes itself, a VPN client, Finder or System Settings.")
        case .appsOffBanner: return ("保护已关闭：无论 VPN 状态如何，这些应用都不会被冻结。", "Protection is off: these apps are not frozen, whatever the VPN does.")
        case .appsAlreadyProtected: return ("{app} 已经在受保护的列表里。", "{app} is protected already.")
        case .appsOtherCopyProtected:
            return ("受保护的是 {app} 的另一份：{path}。你选的这一份没有受到保护，而列表里每个应用只能有一份。要改为保护这一份，请先把 {app} 从列表里移除，再重新选择这一份。",
                    "A different copy of {app} is the protected one: {path}. The copy you chose is not protected, and only one copy of an app can be on the list. To protect this copy instead, remove {app} from the list first and then choose this copy again.")
        case .pageNotInstalled:
            // One text for Apps, Time Zone, the self-check and Settings: what is missing on each
            // of them is the helper's to do.
            return ("这一份 ZoneCloak 还没有安装，所以没有系统助手：受保护的列表、时区和保护的开关都由系统助手负责。安装方法见“概览”页。",
                    "This copy of ZoneCloak is not installed, so it has no system helper: the helper keeps the protected list, sets the time zone and switches the protection. The Overview says how to install it.")
        case .appsCannotProtect:
            return ("{app} 不能加入保护：只有“应用程序”文件夹里的应用和 Apple 自带的应用可以，而且 VPN 客户端、访达、系统设置和 ZoneCloak 自己都不行。",
                    "{app} cannot be protected: only apps in an Applications folder and Apple's own apps can be, and never a VPN client, Finder, System Settings or ZoneCloak itself.")

        case .zoneSub3:
            return ("ZoneCloak 把系统时区设成 VPN 出口所在的时区。管理员也可以改为手动设定。",
                    "ZoneCloak sets the system time zone to the zone of the VPN exit. An administrator can set it by hand instead.")
        case .zoneAcceptedLabel: return ("ZoneCloak 设定的时区", "Zone set by ZoneCloak")
        case .zoneNoneYet: return ("还没有：系统时区仍是这台 Mac 原来的", "None yet: the system time zone is still this Mac's own")
        case .zoneHowLabel: return ("确定方式", "Chosen by")
        case .zoneFollowing: return ("跟随 VPN 出口", "Following the VPN exit")
        case .zoneStopped: return ("已停止跟随：一小时内出口所在地区变化太频繁", "Following stopped: the exit's region changed too often within an hour")
        case .zoneManual: return ("由管理员手动设定", "Set by hand by an administrator")
        case .zoneUnknown: return ("系统助手还没有应答：时区由它设定。", "The system helper has not answered yet: it sets the time zone.")
        case .zoneUnavailable:
            return ("系统助手没有应答：这是它最后说的情况，在它重新应答之前无法更改。",
                    "The system helper does not answer: this is what it said last, and nothing can be changed until it answers again.")
        case .zoneManualTitle: return ("手动设定时区", "Set the zone by hand")
        case .zoneManualAbout:
            return ("手动设定时区后就不再跟随出口：无论 VPN 状态如何，系统时区都是这个时区。受保护的应用仍然只在测得的出口核实后运行。这需要管理员批准。",
                    "Setting the zone by hand stops following the exit: the system zone stays this zone whatever the VPN does. The protected apps still run only once a measured exit is verified. It needs an administrator.")
        case .checkSub3:
            return ("这台 Mac 让其他应用看到了什么、系统助手在这里读得到什么，以及哪些藏不住。",
                    "What this Mac shows other apps, what the system helper can read here, and what cannot be hidden.")

        case .protectionTitle: return ("保护", "Protection")
        case .protectionToggle: return ("VPN 未核实时冻结受保护的应用", "Freeze the protected apps while the VPN is not verified")
        case .protectionOnDetail:
            return ("已开启：只要 VPN 出口没有核实，系统助手就冻结受保护的应用。关闭需要管理员批准。",
                    "On: the system helper freezes the protected apps whenever the VPN exit is not verified. Switching it off needs an administrator.")
        case .protectionOffDetail:
            return ("已关闭：无论 VPN 状态如何都不冻结任何应用，时区保持原样。开启需要管理员批准。",
                    "Off: nothing is frozen, whatever the VPN does, and the time zone is left as it is. Switching it on needs an administrator.")
        case .settingsNotYet: return ("系统助手还没有应答；在它应答之前无法开关保护。", "The system helper has not answered yet; protection cannot be switched until it does.")
        case .settingsUnavailable: return ("系统助手没有应答；在它重新应答之前无法开关保护。", "The system helper does not answer; protection cannot be switched until it answers again.")
        case .regionTitle: return ("地区格式", "Region format")
        case .regionNote:
            return ("地区格式跟随 VPN 出口所在的国家：数字和日期格式、单位（摄氏或华氏、公制或英制）、每周的第一天，以及首选语言后面标的地区（如“英语（中国）”）都会随之改变；改变之前打开的应用可能要重启后才会换过来。语言本身保持不变，但有地区之分的语言（如英式英语、葡萄牙的葡萄牙语）在应用里可能显示成另一种。卸载 ZoneCloak 会恢复你原来的设置。",
                    "Your region format follows the country of the VPN exit: number and date formats, units (°C or °F, metric or imperial), the first day of the week and the region your preferred languages name (as in \"English (China)\") change with it, and apps opened before the change may keep the old one until they restart. Your languages themselves stay as they are, though for a language with regional variants (British English, the Portuguese of Portugal) apps may show another variant. Uninstalling ZoneCloak puts your own settings back.")
        case .regionNowLabel: return ("现在", "Now")
        case .updateText3:
            return ("更新 ZoneCloak：在“终端”里运行发布页上的安装命令，它会请你输入一次密码。",
                    "To update ZoneCloak, run the install command from the releases page in Terminal; it asks for your password once.")
        case .uninstallTitle: return ("卸载", "Uninstall")
        case .uninstallText:
            return ("卸载会恢复 ZoneCloak 改过的东西（时区、各项修正、系统记下的城市）并移除系统助手。在“终端”里运行这条命令，它会请你输入一次密码。",
                    "Uninstalling puts back what ZoneCloak changed (the time zone, the fixes, the stored city) and removes the system helper. Run this command in Terminal; it asks for your password once.")
        case .uninstallElsewhere:
            return ("这个版本没有注明发布位置：请到发布页找卸载命令。", "This build does not say where it was published: find the uninstall command on the releases page.")
        case .quitAbout:
            return ("退出并不会停止保护：系统几秒内会自动重新启动 ZoneCloak。要停止保护，请在上面关闭它。",
                    "Quitting does not stop the protection: the system starts ZoneCloak again by itself within seconds. To stop the protection, switch it off above.")

        case .confirmRestartDetail3:
            return ("它们会正常退出再重新打开，然后重新读取系统时区。隐私窗口、未提交的表单、进行中的下载和通话可能丢失。",
                    "They quit normally and open again, and then read the system time zone anew. Private windows, unsent forms, downloads and calls in progress may be lost.")
        case .confirmOffTitle: return ("关闭保护？", "Switch protection off?")
        case .confirmOffText:
            return ("之后无论 VPN 状态如何，受保护的应用都照常运行：VPN 一断，它们就会用你的真实地址直接上网。需要管理员批准。",
                    "The protected apps then run whatever the VPN does: if it drops, they reach the internet directly, with your real address. An administrator has to approve.")
        case .confirmManualTitle: return ("手动把时区设为 {zone}？", "Set the time zone to {zone} by hand?")
        case .confirmManualText:
            // What the lock does, as the Zone page says it: a zone set by hand is the system zone
            // and nothing more. The apps run on a measured exit only (`LockExit`), and the helper
            // refuses an unverified exit in the Mac's own zone before it looks at the manual zone.
            return ("之后 ZoneCloak 不再跟随 VPN 出口：无论出口在哪里，系统时区都是这个时区。受保护的应用仍然只在测得的出口核实后运行；出口在这台 Mac 原来的时区里时，还要客户端表明检测经过了节点。需要管理员批准。",
                    "ZoneCloak then stops following the VPN exit: the system time zone stays this zone wherever the exit is. The protected apps still run only once a measured exit is verified, and an exit in this Mac's own zone only when the VPN client shows that the check went through a node. An administrator has to approve.")
        case .confirmQuitText3:
            return ("系统几秒内会自动重新启动 ZoneCloak：只要装着，它就一直运行。在它回来之前，受保护的应用可能会被冻结。要停止保护，请在“设置”里关闭（需要管理员批准）。",
                    "The system starts ZoneCloak again by itself within seconds: it keeps running as long as it is installed. Until it is back, the protected apps may freeze. To stop the protection, switch it off in Settings (it needs an administrator).")
        case .confirmQuitNotInstalled:
            return ("这一份 ZoneCloak 还没有安装：它不改时区，也不冻结应用，所以退出它不会改变这台 Mac 上的任何东西。之后要再用，需要你自己重新打开它。",
                    "This copy of ZoneCloak is not installed: it sets no time zone and freezes no app, so quitting it changes nothing on this Mac. It stays closed until you open it again.")

        case .msgWaitingAdmin: return ("正在等待管理员批准…", "Waiting for an administrator to approve…")
        case .msgNotAuthorized: return ("没有做任何更改：没有管理员批准。", "Nothing was changed: no administrator approved it.")
        case .msgRefused: return ("系统助手拒绝了这个请求；它不说明原因。", "The system helper turned the request down; it does not say why.")
        case .msgRestartNotDone:
            return ("有的应用没有退出（可能在等你回答，比如是否保存），所以没有重新打开。处理完它的提问后再试一次。",
                    "An app did not quit (it may be asking you something, such as whether to save), so it was not opened again. Answer it, then try again.")
        case .msgUnreachable: return ("没有做任何更改：系统助手没有应答。", "Nothing was changed: the system helper did not answer.")
        case .msgHelperSilent: return ("系统助手没有应答，现在无法更改。", "Nothing can be changed while the system helper does not answer.")
        case .msgProtectedChanged: return ("受保护的应用已更改。", "The protected apps were changed.")
        case .msgProtectionOn: return ("保护已开启。", "Protection is on.")
        case .msgProtectionOff: return ("保护已关闭。", "Protection is off.")
        case .msgManualSet: return ("时区已改为手动设定。", "The time zone is now set by hand.")
        case .msgFollowing: return ("ZoneCloak 已重新跟随 VPN 出口。", "ZoneCloak follows the VPN exit again.")
        case .msgFixApplied: return ("系统助手正在执行这项修正。", "The system helper applies the fix.")
        case .msgDone: return ("完成。", "Done.")
        case .msgRestartWhileFrozen:
            return ("被冻结的应用无法响应退出请求：等它们恢复运行后再重启。", "Frozen apps cannot answer a request to quit: restart them once they run again.")
        case .msgJobRestored: return ("后台任务已恢复。", "ZoneCloak's background job is back.")
        case .msgJobNotRestored:
            return ("没能恢复后台任务。请拷贝安装命令，粘贴到“终端”里运行，它会把后台任务装回来。",
                    "The background job could not be put back. Copy the install command and run it in Terminal; it puts the job back.")
        case .msgJobNotRestoredNoCommand:
            return ("没能恢复后台任务。请重新安装 ZoneCloak：在“终端”里运行随这个版本一起发布的 install.sh，或者用发布页上给出的命令安装一个正式版本。",
                    "The background job could not be put back. Install ZoneCloak again: run the install.sh published with this build in Terminal, or install a release with the command on the releases page.")
        case .msgJobBackSwitchedOff:
            return ("后台任务的文件已放回，但 ZoneCloak 在“登录项”里被关掉了。请在“允许在后台”里打开 ZoneCloak。",
                    "The background job's file is back, but ZoneCloak is switched off in Login Items. Turn on ZoneCloak under Allow in the Background.")
        case .msgJobBackNotLoaded:
            return ("后台任务的文件已放回，但任务还没有运行。请注销再登录，让它运行起来。",
                    "The background job's file is back, but the job does not run yet. Log out and back in to start it.")

        case .migTitle: return ("0.3 版带来的变化", "What changed with version 0.3")
        case .migScope:
            return ("0.2 版用来影响没有规则的应用的方式已经取消：0.3 直接设定系统时区，对所有应用都有效。",
                    "Version 0.2's way of reaching apps without a rule is gone: 0.3 sets the system time zone itself, for every app.")
        case .migWasOff:
            return ("0.2 版当时是关闭的。0.3 从一开始就保护列出的应用；关闭保护需要管理员批准。",
                    "Version 0.2 was switched off. 0.3 protects the listed apps from the start; switching it off needs an administrator.")
        case .migChosenZone:
            return ("0.2 版用的是你选定的时区。0.3 让整台 Mac 用 VPN 出口所在的时区；手动设定时区需要管理员批准，并会停止跟随。",
                    "Version 0.2 used a zone you chose. 0.3 gives the whole Mac the zone of the VPN exit; a zone set by hand needs an administrator and stops the following.")
        case .migOwnZone:
            return ("{app} 原来有自己单独的时区。0.3 整台 Mac 只有一个时区：{app} 受到保护，和其他应用一样看到出口的时区。",
                    "{app} had a zone of its own. 0.3 has one zone for the whole Mac: {app} is protected and sees the exit's zone like every other app.")
        case .migRealZone:
            return ("{app} 原来保持真实时区。0.3 无法让任何应用保持真实时区，所以它没有受到保护。",
                    "{app} was kept in the real zone. 0.3 cannot keep any app there, so it is not protected.")
        case .migNotInstalled:
            return ("{app} 原来有规则，但在这台 Mac 上找不到，所以没有受到保护。", "{app} had a rule but was not found on this Mac, so it is not protected.")
        case .migOutside:
            return ("{app} 装在“应用程序”文件夹之外，所以没有受到保护：在别的地方，任何程序都能放一份冒充它。",
                    "{app} is installed outside the Applications folders, so it is not protected: anywhere else, any program could put a copy in its place.")
        case .migVPNClient:
            return ("{app} 是 VPN 客户端：冻结它会切断保护所依赖的隧道，所以它没有受到保护。",
                    "{app} is a VPN client: freezing it would cut the very tunnel the protection is about, so it is not protected.")
        case .migListFull: return ("{app} 没有受到保护：列表已满。", "{app} is not protected: the list was full.")
        case .migUnusable: return ("丢弃了 {count} 条无法使用的规则。", "{count} rule(s) that could not be used were dropped.")

        case .menuHeadConnecting: return ("ZoneCloak：正在等待系统助手", "ZoneCloak: waiting for the system helper")
        case .menuHeadOff: return ("ZoneCloak：保护已关闭", "ZoneCloak: protection is off")
        case .menuHeadAgent: return ("ZoneCloak：应用已冻结（系统助手无应答）", "ZoneCloak: apps frozen (the system helper is silent)")
        case .menuHeadNotInstalled: return ("ZoneCloak：还没有安装", "ZoneCloak: not installed")
        case .menuHeadHelperSilent: return ("ZoneCloak：系统助手没有应答", "ZoneCloak: the system helper does not answer")
        case .menuHeadSessionEnding: return ("ZoneCloak：正在注销（暂不冻结）", "ZoneCloak: the session is ending (nothing is frozen)")
        case .menuHeadNothing: return ("ZoneCloak：还没有受保护的应用", "ZoneCloak: no app protected yet")
        case .menuHeadFrozen: return ("ZoneCloak：受保护的应用已冻结", "ZoneCloak: protected apps frozen")
        case .menuHeadThawing: return ("ZoneCloak：应用马上恢复运行", "ZoneCloak: apps go on in a moment")
        case .menuHeadProtected: return ("ZoneCloak：已受保护", "ZoneCloak: protected")
        case .menuWhy: return ("原因：{kinds}", "Why: {kinds}")
        case .menuMarkFrozen: return ("已冻结", "Frozen")
        case .menuMoreToDo: return ("窗口里还有 {count} 项", "{count} more in the window")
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
        case .abMenuItem: return ("关于 ZoneCloak…", "About ZoneCloak…")
        // The app menu's item opens a window of its own and asks nothing: no ellipsis, as in every Mac app.
        case .abAppMenuItem: return ("关于 ZoneCloak", "About ZoneCloak")
        case .abVersion: return ("版本 {version}（{build}）", "Version {version} ({build})")
        case .abVersionOnly: return ("版本 {version}", "Version {version}")
        case .abTagline:
            return ("让整台 Mac 的时区跟随 VPN 出口，守住你的位置隐私",
                    "Your Mac's time zone follows your VPN exit, and your location stays private")
        case .abAuthor: return ("由 王宇昂 设计与开发", "Designed and developed by WANG Yu'ang")
        // Chinese punctuation around the Chinese name (`Strings03Tests`); the English line is the Info.plist's.
        case .abCopyright: return ("© 2026 WANG Yu'ang（王宇昂）", "© 2026 WANG Yu'ang (王宇昂)")
        case .abLicense: return ("MIT 许可证", "MIT License")
        case .abViewLicense: return ("查看许可证", "View License")
        case .abWebsite: return ("网站", "Website")
        case .abPrivacy: return ("隐私", "Privacy")
        case .abCheckForUpdates: return ("检查更新…", "Check for Updates…")
        case .abPrivacyNothing:
            return ("ZoneCloak 没有账号，没有统计，也没有崩溃报告：它不收集任何关于你的信息。",
                    "ZoneCloak has no account, no analytics and no crash reports: it collects nothing about you.")
        case .abPrivacyExit:
            return ("为了知道 VPN 从哪里出去，它会向公共 IP 服务（ipify、Cloudflare、ipinfo 等）询问出口的地址和时区，而且只在流量确实走 VPN 时才问：它们看到的是 VPN 的出口。",
                    "To learn where your VPN exits, it asks public IP services (ipify, Cloudflare, ipinfo and others) for the exit's address and time zone, and only while traffic goes through the VPN: what they see is the VPN's exit.")
        case .abPrivacyDNS:
            return ("为了确认 DNS 走 VPN，它可能向本机上或经 VPN 到达的 DNS 服务器发一个随机名字的查询。它不查找、也不连接你网络上的其他设备。",
                    "To check that DNS goes through the VPN, it may send one query for a made-up name to a DNS server on this Mac or reached through the VPN. It does not look for or connect to other devices on your network.")
        case .abPrivacyUpdates:
            return ("检查更新时连接 GitHub，请求里不带任何能认出这台 Mac 的信息。自动检查只在走 VPN 时进行；在 VPN 之外手动检查会先问你。",
                    "Update checks go to GitHub and carry nothing that identifies this Mac. Automatic checks run only through the VPN; a check you ask for outside the VPN asks you first.")
        case .abPrivacyLocal:
            return ("VPN 客户端的控制接口只在本机读取，节点名和密钥不会发往别处。设置和日志都留在这台 Mac 上。",
                    "Your VPN client's controller is read only on this Mac; node names and keys go nowhere else. Settings and logs stay on this Mac.")
        case .abLicenseMissing:
            return ("找不到随 App 附带的许可证文件。ZoneCloak 以 MIT 许可证发布。",
                    "The license file that comes with the app could not be found. ZoneCloak is released under the MIT License.")
        case .abAcknowledgements:
            return ("致谢：更新校验内置 Sigstore 项目公开的 Fulcio 证书与 Rekor 公钥；时区名称对照表取自 Unicode CLDR（Unicode 许可）。App 中没有第三方代码。",
                    "Acknowledgements: update verification embeds the Sigstore project's public Fulcio certificates and Rekor key; the time zone name tables come from Unicode CLDR (Unicode License). The app contains no third-party code.")
        case .abDone: return ("完成", "Done")
        default: return nil
        }
    }
}
