import Foundation

// The window's part of the Chrome country reset (0.4.6, spec §2.5 b and c): the Leak Test's line of
// the country the browsers remember offers to reset Chrome's, with an administrator, only where
// that helps (Chrome remembers a country other than the VPN location's), only to a helper that
// knows the request (`FixVersions.helperKnowsRequest`), and only while Chrome is seen closed
// (`WindowInput03.chromeRunning`, which the agent reads): Chrome writes its Local State when it
// quits, and would put the country back. The helper looks at its process table again, and the
// subcommand that edits the file once more (`BrowserPrefs.chromeRunning`).

extension Page {
    /// The reset's button on the browser-country line, and, while Chrome runs or may run, what to
    /// do first; `nil` and `nil` on any other line, or where the reset cannot help.
    func chromeCountryLeakAction(_ line: EnvironmentLine) -> (action: ActionItem?, note: String?) {
        let request = AdminRequest.resetBrowserCountry(.chrome)
        guard line.id == "browserCountry", line.verdict == .attention, !notInstalled,
              case .finished(let facts) = input.environment, let chrome = FixPlan.countryCode(facts.chromeCountry),
              let exit = FixPlan.countryCode(input.exitCountry), chrome != exit,
              FixVersions.helperKnowsRequest(request, version: input.helperVersion) else { return (nil, nil) }
        let closed = input.chromeRunning == false
        let action = ActionItem(id: "check.env.browserCountry.reset", title: t(.btnResetChromeCountry),
                                action: .resetBrowserCountry(.chrome), enabled: canAsk && closed)
        return (action, closed ? nil : t(.envChromeQuitFirst))
    }
}

extension Strings {
    /// The texts of the reset's button (0.4.6); `nil` for a key this table does not have.
    static func browser046(_ key: StringKey) -> (zh: String, en: String)? {
        switch key {
        case .btnResetChromeCountry: return ("重置 Chrome 记着的国家…", "Reset Chrome's Country…")
        case .envChromeQuitFirst: return ("先退出 Chrome，才能重置它记着的国家。", "Quit Chrome first to reset the country it remembers.")
        default: return nil
        }
    }
}
