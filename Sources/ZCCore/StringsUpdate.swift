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
            return ("从 GitHub 下载并校验签名，不发送可识别这台 Mac 的信息。安装无需密码。",
                    "Updates are downloaded from GitHub and verified before they're installed. Nothing that identifies your Mac is sent. No password is needed.")
        case .updModeTitle: return ("有新版本时", "When an update is available")
        case .updModeAutomatic: return ("自动安装", "Install automatically")
        case .updModeNotify: return ("通知我", "Notify me")
        case .updModeOff: return ("不检查", "Don't check")
        case .updCheckNow: return ("立即检查", "Check Now")
        case .updInstall: return ("安装", "Install")
        case .updStatusLabel: return ("状态", "Status")
        case .updNoRepository: return ("此版本未注明发布位置，无法检查更新", "This build doesn't say where it's published, so it can't check for updates")
        case .updNever: return ("尚未检查", "Not checked yet")
        case .updChecking: return ("正在检查…", "Checking…")
        case .updUpToDate: return ("已是最新版本 · {when}检查", "Up to date · Checked {when}")
        case .updCheckFailed: return ("无法检查更新，稍后将自动重试", "Couldn't check for updates. ZoneCloak will try again later.")
        case .updAvailable: return ("有新版本 {version}", "Version {version} is available")
        case .updNeedsNewerSystem: return ("{version} 需要更新版本的 macOS", "Version {version} requires a newer version of macOS")
        case .updDownloading: return ("正在下载 {version}…", "Downloading {version}…")
        case .updDownloadFailed: return ("无法下载 {version}，稍后将自动重试", "Couldn't download {version}. ZoneCloak will try again later.")
        case .updWaitingQuiet: return ("{version} 已下载，将在你空闲时安装", "{version} is downloaded and installs when your Mac is idle")
        case .updInstalling: return ("正在安装 {version}…受保护的 App 会短暂暂停", "Installing {version}… Protected apps pause briefly.")
        case .updInstalled: return ("已更新到 {version}", "Updated to {version}")
        case .updFailedProvenance: return ("此更新与已发布的版本不符，未安装", "This update doesn't match the published build, so it wasn't installed")
        case .updFailedNotApplicable:
            return ("此更新不比当前版本新，或不是正式版本，未安装",
                    "This update isn't newer than the installed version or isn't a release, so it wasn't installed")
        case .updFailedLocal:
            return ("这台 Mac 上出现问题，更新未安装，当前版本不变",
                    "Something went wrong on this Mac, so the update wasn't installed. Your current version is unchanged")
        case .updFailedSwap:
            return ("无法安装 {version}，当前版本仍在运行。如需手动更新，请在终端中运行以下命令：",
                    "Couldn't install {version}. Your current version is still running. To update manually, run this command in Terminal:")
        case .updFailedSwapNoCommand: return ("无法安装新版本，当前版本仍在运行", "Couldn't install the new version. Your current version is still running")
        case .updNoTunnelNote: return ("VPN 未连接，自动检查和下载将在连接后进行", "The VPN isn't connected. Automatic checks and downloads wait until it is")
        case .updConfirmCheckTitle: return ("不经 VPN 检查更新？", "Check Without the VPN?")
        case .updConfirmInstallTitle: return ("不经 VPN 下载更新？", "Download Without the VPN?")
        case .updConfirmOffVPNText:
            return ("此请求不经过 VPN，GitHub 会看到你的真实 IP 地址。",
                    "This request won't go through the VPN, so GitHub will see your real IP address.")
        // Said for DNS outside the tunnel and for DNS that cannot be told (`UpdateDNSGate`: no
        // resolver read, no word from the helper): "cannot confirm" is true of both.
        case .updConfirmDNSOffVPNText:
            return ("VPN 已连接，但无法确认 DNS 经过 VPN。你所在网络的 DNS 可能会看到这台 Mac 在访问 GitHub。",
                    "The VPN is connected, but ZoneCloak can't confirm that your DNS goes through it. Your network's DNS may see that your Mac contacts GitHub.")
        case .updNoDNSTunnelNote:
            return ("无法确认 DNS 经过 VPN，自动检查和下载将在确认后进行",
                    "ZoneCloak can't confirm that your DNS goes through the VPN. Automatic checks and downloads wait until it can")
        case .updCliNeedsWindowDNS:
            return ("无法确认 DNS 经过 VPN，你所在网络的 DNS 可能会看到此请求。请在 ZoneCloak 的“设置”中确认。",
                    "ZoneCloak can't confirm that your DNS goes through the VPN, so your network's DNS may see this request. Confirm it in ZoneCloak Settings.")
        case .updConfirmContinue: return ("继续", "Continue")
        case .updCardAvailableTitle: return ("有新版本 {version}", "Version {version} Is Available")
        case .updCardAvailableText:
            return ("点按“安装”即可下载并安装，受保护的 App 会短暂暂停。无需密码。",
                    "Click Install to download and install it. Protected apps pause briefly, and no password is needed.")
        case .updCardFailedTitle: return ("更新未安装", "Update Not Installed")
        case .updNoticeAvailable:
            return ("ZoneCloak {version} 可以安装了。在 ZoneCloak 中点按“安装”。",
                    "ZoneCloak {version} is available. Open ZoneCloak and click Install.")
        case .updNoticeFailedSwap:
            return ("无法安装 {version}，当前版本仍在运行。打开 ZoneCloak 查看详情。",
                    "Couldn't install {version}. Your current version is still running. Open ZoneCloak for details.")
        case .updAgoNow: return ("刚刚", "just now")
        case .updAgoMinutes_one: return ("{count} 分钟前", "{count} minute ago")
        case .updAgoMinutes_other: return ("{count} 分钟前", "{count} minutes ago")
        case .updAgoHours_one: return ("{count} 小时前", "{count} hour ago")
        case .updAgoHours_other: return ("{count} 小时前", "{count} hours ago")
        case .updAgoDays_one: return ("{count} 天前", "{count} day ago")
        case .updAgoDays_other: return ("{count} 天前", "{count} days ago")
        case .updMsgBusy: return ("正在进行中，请稍候", "Already in progress")
        case .updMsgNothingToInstall: return ("没有可安装的新版本", "There's no update to install")
        case .updFailedIncomplete:
            return ("无法安装 {version}，且未能完全恢复当前版本。请在终端中运行以下命令重新安装：",
                    "Couldn't install {version}, and your current version couldn't be fully restored. To reinstall, run this command in Terminal:")
        case .updFailedIncompleteNoCommand:
            return ("无法安装新版本，且未能完全恢复当前版本。请重新安装 ZoneCloak。",
                    "Couldn't install the new version, and your current version couldn't be fully restored. Reinstall ZoneCloak.")
        case .updMsgRouteChanged: return ("VPN 刚刚断开，未发送请求。如需继续，请再点按一次。", "The VPN just disconnected, so nothing was sent. To continue, click again.")
        case .updCliNeedsWindow:
            return ("VPN 未连接，此请求将不经过 VPN。请在 ZoneCloak 的“设置”中确认。",
                    "The VPN isn't connected, so this request wouldn't go through it. Confirm it in ZoneCloak Settings.")
        case .updCliCheckStarted: return ("正在检查更新", "Checking for updates")
        case .updCliInstallStarted: return ("正在安装更新", "Installing the update")
        case .updCliUsage: return ("用法：zonecloak update [check|install|status]", "usage: zonecloak update [check|install|status]")
        case .updFailedSystemTooOld: return ("此更新需要更新版本的 macOS，未安装", "This update requires a newer version of macOS, so it wasn't installed")
        case .updFailedAppManagement:
            return ("macOS 的“App 管理”不允许替换 ZoneCloak，无法安装 {version}，当前版本仍在运行。如需手动更新，请在终端中运行以下命令：",
                    "macOS App Management didn't allow ZoneCloak to be replaced, so {version} wasn't installed. Your current version is still running. To update manually, run this command in Terminal:")
        case .updFailedAppManagementNoCommand:
            return ("macOS 的“App 管理”不允许替换 ZoneCloak，无法安装新版本，当前版本仍在运行",
                    "macOS App Management didn't allow ZoneCloak to be replaced, so the new version wasn't installed. Your current version is still running")
        case .updFailedNotBack:
            return ("无法安装 {version}，也无法确定当前版本已完全恢复。请在终端中运行以下命令重新安装：",
                    "Couldn't install {version}, and ZoneCloak can't tell whether your current version was fully restored. To reinstall, run this command in Terminal:")
        case .updFailedNotBackNoCommand:
            return ("无法安装新版本，也无法确定当前版本已完全恢复。请重新安装 ZoneCloak。",
                    "Couldn't install the new version, and ZoneCloak can't tell whether your current version was fully restored. Reinstall ZoneCloak.")
        case .updNoticeFailedAppManagement:
            return ("macOS 的“App 管理”不允许替换 ZoneCloak，无法安装 {version}，当前版本仍在运行。打开 ZoneCloak 查看详情。",
                    "macOS App Management didn't allow ZoneCloak to be replaced, so {version} wasn't installed. Your current version is still running. Open ZoneCloak for details.")
        case .updNoticeFailedIncomplete:
            return ("无法安装 {version}，且未能完全恢复当前版本。打开 ZoneCloak 查看详情。",
                    "Couldn't install {version}, and your current version couldn't be fully restored. Open ZoneCloak for details.")
        case .updNoticeFailedNotBack:
            return ("无法安装 {version}，也无法确定当前版本已完全恢复。打开 ZoneCloak 查看详情。",
                    "Couldn't install {version}, and ZoneCloak can't tell whether your current version was fully restored. Open ZoneCloak for details.")
        case .updCheckFailedNoRetry: return ("无法检查更新（{when}）", "Couldn't check for updates ({when})")
        case .updDownloadFailedManual: return ("无法下载 {version}。如需重新下载，请点按“安装”", "Couldn't download {version}. To try again, click Install")
        case .updTestTrust: return ("测试信任根已启用，这台 Mac 应仅用于测试", "A test trust root is in use. Use this Mac for testing only.")
        default: return daemonVPN(key)
        }
    }
}
