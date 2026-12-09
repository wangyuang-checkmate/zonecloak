import Foundation

// The texts of updates (0.4.0). One more table of `Strings`, in a file of its own: the keys are
// in `StringKey`, and the test that keeps both languages in step covers them like every other.
//
// One rule holds for every text here that speaks of a failure: only `updFailedSwap` is followed
// by a command (`UpdateText.failure` decides, from the kind of the failure alone). No other text
// names a command, a page or an address: after a refusal on provenance, whoever replaced the
// download must not be the one who tells the user what to run next.

extension Strings {
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func updates(_ key: StringKey) -> (zh: String, en: String) {
        switch key {
        case .updSection: return ("软件更新", "Software Update")
        case .updAbout:
            return ("新版本从 GitHub 获取，请求里不带任何能认出这台 Mac 的信息。安装之前，系统助手会核对它确实是公开发布的那一份构建；核对不过就不安装。安装不需要输入密码。",
                    "New versions come from GitHub; the request carries nothing that identifies this Mac. Before anything is installed, the system helper checks that it is exactly the build that was published, and installs nothing that is not. Installing asks for no password.")
        case .updModeTitle: return ("有新版本时", "When an update is available")
        case .updModeAutomatic: return ("自动安装", "Install automatically")
        case .updModeNotify: return ("通知我", "Notify me")
        case .updModeOff: return ("不检查", "Don't check")
        case .updCheckNow: return ("立即检查", "Check Now")
        case .updInstall: return ("安装", "Install")
        case .updStatusLabel: return ("状态", "Status")
        case .updNoRepository: return ("这个版本没有注明发布位置，无法检查更新", "This build does not say where it was published, so it cannot check for updates")
        case .updNever: return ("还没有检查过", "Not checked yet")
        case .updChecking: return ("正在检查…", "Checking…")
        case .updUpToDate: return ("已是最新版本（{when}检查）", "Up to date (checked {when})")
        case .updCheckFailed: return ("没能检查更新（{when}），稍后会再试", "Could not check for updates ({when}); it will be tried again later")
        case .updAvailable: return ("有新版本 {version}", "Version {version} is available")
        case .updNeedsNewerSystem: return ("新版本 {version} 需要更新的 macOS，这台 Mac 装不了", "Version {version} needs a newer macOS than this Mac has")
        case .updDownloading: return ("正在下载 {version}…", "Downloading {version}…")
        case .updDownloadFailed: return ("没能下载 {version}，稍后会再试", "Could not download {version}; it will be tried again later")
        case .updWaitingQuiet: return ("{version} 已下载，等你暂时不用电脑时安装", "{version} is downloaded and will be installed when the Mac is not in use")
        case .updInstalling: return ("正在安装 {version}…受保护的应用会暂停十几秒", "Installing {version}… Protected apps pause for some seconds")
        case .updInstalled: return ("已更新到 {version}", "Updated to {version}")
        case .updFailedProvenance: return ("这个更新与已发布的构建不符，没有安装", "This update does not match the published build. It was not installed")
        case .updFailedNotApplicable:
            return ("这个更新不比现在安装的版本新，或者不是正式版，没有安装", "This update is not newer than the installed version, or is not a release. It was not installed")
        case .updFailedLocal: return ("这台 Mac 上出了问题，更新没有安装；现在的版本没有变化", "Something went wrong on this Mac and the update was not installed. The installed version is unchanged")
        case .updFailedSwap:
            return ("没能装上 {version}，已退回原来的版本。可以在“终端”里运行下面这条命令来更新：",
                    "Version {version} could not be put in place, and the previous version is back. You can update by running this command in Terminal:")
        case .updFailedSwapNoCommand: return ("没能装上新版本，已退回原来的版本", "The new version could not be put in place, and the previous version is back")
        case .updNoTunnelNote: return ("现在没有连 VPN：自动检查和下载会等连上以后再进行", "The VPN is not connected: automatic checks and downloads wait until it is")
        case .updConfirmCheckTitle: return ("不经过 VPN 检查更新？", "Check without the VPN?")
        case .updConfirmInstallTitle: return ("不经过 VPN 下载更新？", "Download without the VPN?")
        case .updConfirmOffVPNText: return ("这次请求不会经过 VPN，GitHub 会看到你真实的网络地址。", "This request goes out without the VPN: GitHub sees your address.")
        // Said for DNS outside the tunnel and for DNS that cannot be told (`UpdateDNSGate`: no
        // resolver read, no word from the helper): "cannot confirm" is true of both.
        case .updConfirmDNSOffVPNText:
            return ("VPN 已连接，但无法确认这台 Mac 的 DNS 经过 VPN：你所在网络的 DNS 可能会看到这台 Mac 在访问 GitHub。",
                    "The VPN is connected, but ZoneCloak cannot confirm that this Mac's DNS goes through it: the DNS of your network may see that this Mac contacts GitHub.")
        case .updNoDNSTunnelNote:
            return ("无法确认这台 Mac 的 DNS 经过 VPN：自动检查和下载会等确认以后再进行",
                    "ZoneCloak cannot confirm that this Mac's DNS goes through the VPN: automatic checks and downloads wait until it can")
        case .updCliNeedsWindowDNS:
            return ("无法确认这台 Mac 的 DNS 经过 VPN，这次请求要查的地址可能会被你所在网络的 DNS 看到。请在 ZoneCloak 窗口的“设置”页里操作并确认。",
                    "ZoneCloak cannot confirm that this Mac's DNS goes through the VPN, so the DNS of your network may see this request's lookup. Use the Settings page of the ZoneCloak window and confirm there.")
        case .updConfirmContinue: return ("继续", "Continue")
        case .updCardAvailableTitle: return ("有新版本 {version}", "Version {version} is available")
        case .updCardAvailableText:
            return ("点“安装”后会下载并装上，受保护的应用会暂停十几秒。不需要输入密码。", "Install downloads it and puts it in place; protected apps pause for some seconds. No password is asked.")
        case .updCardFailedTitle: return ("更新没有装上", "The update was not installed")
        case .updNoticeAvailable: return ("ZoneCloak {version} 可以安装了。打开 ZoneCloak 的窗口，点“安装”。", "ZoneCloak {version} is available. Open the ZoneCloak window and click Install.")
        case .updNoticeFailedSwap: return ("没能装上 {version}，已退回原来的版本。打开 ZoneCloak 的窗口查看。", "Version {version} could not be put in place, and the previous version is back. Open the ZoneCloak window for more.")
        case .updAgoNow: return ("刚刚", "just now")
        case .updAgoMinutes: return ("{count} 分钟前", "{count} min ago")
        case .updAgoHours: return ("{count} 小时前", "{count} h ago")
        case .updAgoDays: return ("{count} 天前", "{count} d ago")
        case .updMsgBusy: return ("正在进行中，请稍等", "Already under way; one moment")
        case .updMsgNothingToInstall: return ("没有可以安装的新版本", "There is no new version to install")
        case .updFailedIncomplete:
            return ("没能装上 {version}，原来的版本也没能完全恢复。请在“终端”里运行下面这条命令重新安装：",
                    "Version {version} could not be put in place, and the previous version could not be fully restored. Install again by running this command in Terminal:")
        case .updFailedIncompleteNoCommand:
            return ("没能装上新版本，原来的版本也没能完全恢复。请重新安装 ZoneCloak。",
                    "The new version could not be put in place, and the previous version could not be fully restored. Please install ZoneCloak again.")
        case .updMsgRouteChanged:
            return ("VPN 刚刚断开了，这次没有发出请求。要继续，请再点一次。", "The VPN has just disconnected, so nothing was sent. Click again to go on.")
        case .updCliNeedsWindow:
            return ("现在没有连 VPN，这次请求不会经过 VPN。请在 ZoneCloak 窗口的“设置”页里操作并确认。",
                    "The VPN is not connected, so this request would go out without it. Use the Settings page of the ZoneCloak window and confirm there.")
        case .updCliCheckStarted: return ("已开始检查更新", "Checking for updates")
        case .updCliInstallStarted: return ("已开始安装更新", "Installing the update")
        case .updCliUsage: return ("用法：zonecloak update [check|install|status]", "usage: zonecloak update [check|install|status]")
        case .updFailedSystemTooOld:
            return ("这个更新需要更新版本的 macOS，这台 Mac 装不了，没有安装", "This update needs a newer version of macOS than this Mac has. It was not installed")
        case .updFailedAppManagement:
            return ("macOS 的“App 管理”不允许替换 ZoneCloak，没能装上 {version}，已退回原来的版本，它会继续运行。可以在“终端”里运行下面这条命令来更新：",
                    "macOS \"App Management\" did not allow ZoneCloak to be replaced, so version {version} was not put in place, and the previous version is back and keeps running. You can update by running this command in Terminal:")
        case .updFailedAppManagementNoCommand:
            return ("macOS 的“App 管理”不允许替换 ZoneCloak，没能装上新版本，已退回原来的版本，它会继续运行",
                    "macOS \"App Management\" did not allow ZoneCloak to be replaced, so the new version was not put in place, and the previous version is back and keeps running")
        case .updFailedNotBack:
            return ("没能装上 {version}，也不能确定原来的版本已完全恢复。请在“终端”里运行下面这条命令重新安装：",
                    "Version {version} could not be put in place, and it is not certain that the previous version was fully restored. Install again by running this command in Terminal:")
        case .updFailedNotBackNoCommand:
            return ("没能装上新版本，也不能确定原来的版本已完全恢复。请重新安装 ZoneCloak。",
                    "The new version could not be put in place, and it is not certain that the previous version was fully restored. Please install ZoneCloak again.")
        case .updNoticeFailedAppManagement:
            return ("macOS 的“App 管理”不允许替换 ZoneCloak，没能装上 {version}，已退回原来的版本。打开 ZoneCloak 的窗口查看。",
                    "macOS \"App Management\" did not allow ZoneCloak to be replaced: version {version} was not put in place, and the previous version is back. Open the ZoneCloak window for more.")
        case .updNoticeFailedIncomplete:
            return ("没能装上 {version}，原来的版本也没能完全恢复。打开 ZoneCloak 的窗口查看。",
                    "Version {version} could not be put in place, and the previous version could not be fully restored. Open the ZoneCloak window for more.")
        case .updNoticeFailedNotBack:
            return ("没能装上 {version}，也不能确定原来的版本已完全恢复。打开 ZoneCloak 的窗口查看。",
                    "Version {version} could not be put in place, and it is not certain that the previous version was fully restored. Open the ZoneCloak window for more.")
        case .updCheckFailedNoRetry: return ("没能检查更新（{when}）", "Could not check for updates ({when})")
        case .updDownloadFailedManual: return ("没能下载 {version}。要重新下载，请点“安装”", "Could not download {version}. To download it again, click Install")
        case .updTestTrust:
            return ("测试信任根已启用：这台 Mac 只应是测试机", "A test trust root is in use: this Mac should only be a test machine")
        default: return daemonVPN(key)
        }
    }
}
