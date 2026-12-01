import AppKit
import ZCCore
import ZCMac

/// The things the service asks the app to do: touch the system outside the tool's own files,
/// run the self-check, show something, end the process.
final class AppHost: ServiceHost {
    var doctor: DoctorRunner?
    var onShowMenu: ((Double) -> Void)?
    var onTerminate: (() -> Void)?
    /// Told when the zone variable of the login session was set (the zone) or removed (`nil`)
    /// through this host: every app started without a zone of its own inherits it from that
    /// moment, and the engine has to know.
    var onSessionZone: ((ZoneID?) -> Void)?

    func runDoctor(_ options: DoctorOptions, completion: @escaping (DoctorReport) -> Void) {
        guard let doctor = doctor else {
            completion(DoctorRunner.unavailableReport())
            return
        }
        doctor.run(options, completion: completion)
    }

    func environmentFacts(_ completion: @escaping (EnvironmentFacts) -> Void) {
        // It runs two small system tools and asks CoreLocation: off the main thread, answered on it.
        DispatchQueue.global(qos: .userInitiated).async {
            let facts = EnvironmentProbe.collect()
            DispatchQueue.main.async { completion(facts) }
        }
    }

    func showMenu(holdSeconds: Double) { onShowMenu?(holdSeconds) }

    var onShowWindow: ((WindowRequest, @escaping (String) -> Void) -> Void)?
    var onWindowText: ((WindowRequest) -> String)?
    var onPressControl: ((String) -> String?)?

    func showWindow(_ request: WindowRequest, completion: @escaping (String) -> Void) {
        guard let show = onShowWindow else { return completion("") }
        show(request, completion)
    }
    func windowText(_ request: WindowRequest) -> String { onWindowText?(request) ?? "" }
    func pressControl(_ id: String) -> String? { onPressControl.map { $0(id) } ?? "there is no window" }

    func terminate() { onTerminate?() }

    func read(_ target: OwnedTarget) -> PlistValue? {
        switch target {
        case .loginItem:
            return LoginItem.isRegistered ? .bool(true) : nil
        case .sessionEnv(let name):
            return SystemFacts.sessionVariable(name).map { .string($0) }
        case .preference:
            return nil
        }
    }

    func apply(_ op: ManifestOp) -> Bool {
        switch op {
        case .write(.loginItem, _):
            return LoginItem.register()
        case .restore(.loginItem, let prior):
            return prior == nil ? LoginItem.unregister() : LoginItem.register()
        case .write(.sessionEnv(let name), .string(let value)):
            return setSessionVariable(name, value)
        case .restore(.sessionEnv(let name), let prior):
            if case .string(let value)? = prior { return setSessionVariable(name, value) }
            return setSessionVariable(name, nil)
        default:
            return false
        }
    }

    private func setSessionVariable(_ name: String, _ value: String?) -> Bool {
        guard SystemFacts.setSessionVariable(name, value) else { return false }
        if name == "TZ" { onSessionZone?(value) }
        return true
    }

    func installedPath(of bundleID: BundleID) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path
    }

    var loginItemNeedsApproval: Bool { LoginItem.needsApproval }
}
