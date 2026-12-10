import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt
import SystemConfiguration
import ZCCore

/// The events the helper decides on, each handed to the core queue (spec v2 §3):
/// - power (IORegisterForSystemPower): the apps are frozen before the Mac sleeps, and the sleep is
///   allowed only after the freeze; a wake makes the exit unconfirmed until the agent confirms it
///   after the wake (`HelperPower.woke`) and is a change for the fast thaw (`lastChange`). It gives
///   no notice of a shutdown or a restart: those come from the agent (`sessionEnding`) and SIGTERM.
/// - the network (SCDynamicStore State:/Network/Global/IPv4, /IPv6, /DNS, /Proxies): a change of
///   what can move the exit (`NetworkSignature`) reads the facts again and counts for the fast thaw.
/// - the routing socket (route(4)): a route, an address or an interface that can move traffic
///   (`RouteMessage.movesTraffic`) reads the facts again within a tenth of a second. A client's
///   TUN coming and going changes only its own routes, which the keys above do not show.
/// - the console user (State:/Users/ConsoleUser): ends a session's "ending" (spec v2 §3).
/// - the zone link (Darwin notification com.apple.system.timezone, which notifyd posts at every
///   change of the link): the zone guard looks at once instead of at the next second.
/// - SIGTERM: thaw everything and end (`Helper.stop`).
final class SystemEvents {
    /// IOMessage.h values (xnu iokit/IOKit/IOMessage.h); Swift does not import these macros.
    static let canSystemSleep: UInt32 = 0xE000_0270
    static let systemWillSleep: UInt32 = 0xE000_0280
    static let systemHasPoweredOn: UInt32 = 0xE000_0300

    static let networkKeys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6", "State:/Network/Global/DNS",
                              "State:/Network/Global/Proxies"]
    static let consoleKey = "State:/Users/ConsoleUser"

    private unowned let helper: Helper
    private var store: SCDynamicStore?
    private var rootPort: io_connect_t = 0
    private var notifier: io_object_t = 0
    private var powerPort: IONotificationPortRef?
    private var signals: [DispatchSourceSignal] = []
    /// The network as the last notice left it; the system DNS fix's hold compares it (0.4.4).
    private(set) var signature: NetworkSignature?
    private var consoleUID: uid_t?
    private var routes: DispatchSourceRead?
    private var routeReadingPending = false
    private var lastRouteReading = -Double.infinity
    /// How long a burst of routing messages (a TUN's routes and addresses going together) is
    /// given to end before the one reading it causes.
    static let routeSettle: Double = 0.1
    /// Readings set off by routing messages are this far apart at least: any program may write
    /// messages the kernel passes on, and a flood of them must not keep root reading the network
    /// back to back (review HS-3). The first change of a quiet network is still read after
    /// `routeSettle`.
    static let routeGap: Double = 1

    init(helper: Helper) {
        self.helper = helper
    }

    func start() {
        startSignals()
        startPower()
        startStore()
        startRoutes()
        startZoneNotification()
    }

    // MARK: Signals

    private func startSignals() {
        for (number, action) in [(SIGTERM, { [weak self] in self?.helper.stop() }), (SIGHUP, {}), (SIGPIPE, {})] as [(Int32, () -> Void)] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: helper.core)
            source.setEventHandler(handler: action)
            source.resume()
            signals.append(source)
        }
    }

    // MARK: Power

    private func startPower() {
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        rootPort = IORegisterForSystemPower(refcon, &powerPort, { refcon, _, messageType, messageArgument in
            guard let refcon = refcon else { return }
            Unmanaged<SystemEvents>.fromOpaque(refcon).takeUnretainedValue().power(messageType, messageArgument)
        }, &notifier)
        guard rootPort != 0, let port = powerPort else {
            helper.log.write("power notices are not available")
            return
        }
        IONotificationPortSetDispatchQueue(port, helper.core)
    }

    /// Called on the core queue (the notification port's queue).
    private func power(_ message: UInt32, _ argument: UnsafeMutableRawPointer?) {
        switch message {
        case SystemEvents.canSystemSleep:
            IOAllowPowerChange(rootPort, Int(bitPattern: argument))
        case SystemEvents.systemWillSleep:
            helper.power = .goingToSleep
            helper.reconcile("the Mac goes to sleep")
            // Frozen first, then the sleep is allowed.
            IOAllowPowerChange(rootPort, Int(bitPattern: argument))
        case SystemEvents.systemHasPoweredOn:
            helper.power = .woke(at: helper.clock.now())
            helper.lastChange = helper.now
            helper.reconcile("the Mac woke")
            // The kept lease looks at once (not after the whole reading): the Mac may have woken
            // on another network, the old setup still in place. [unverified]
            LeasePin.noteWake(&helper.leasePinMemory, now: helper.now)
            helper.considerLeasePin("the Mac woke")
            helper.refreshFacts("wake")
        default:
            break
        }
    }

    // MARK: The network and the console user

    private func startStore() {
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil,
                                            copyDescription: nil)
        guard let store = SCDynamicStoreCreate(nil, HelperNames.label as CFString, { _, keys, info in
            guard let info = info else { return }
            let changed = (keys as NSArray as? [String]) ?? []
            Unmanaged<SystemEvents>.fromOpaque(info).takeUnretainedValue().storeChanged(changed)
        }, &context) else {
            helper.log.write("network notices are not available")
            return
        }
        self.store = store
        signature = currentSignature()
        consoleUID = currentConsoleUID()
        guard SCDynamicStoreSetNotificationKeys(store, (SystemEvents.networkKeys + [SystemEvents.consoleKey]) as CFArray, nil),
              SCDynamicStoreSetDispatchQueue(store, helper.core) else {
            helper.log.write("network notices could not be set up")
            return
        }
    }

    /// Called on the core queue.
    private func storeChanged(_ keys: [String]) {
        if keys.contains(SystemEvents.consoleKey) {
            let uid = currentConsoleUID()
            if uid != consoleUID {
                consoleUID = uid
                helper.session.resumed()
                helper.reconcile("the console user changed")
            }
        }
        guard keys.contains(where: SystemEvents.networkKeys.contains) else { return }
        let now = currentSignature()
        guard now != signature else { return }
        signature = now
        helper.lastChange = helper.now
        helper.reconcile("the network changed")
        helper.refreshFacts("network")
    }

    private func value(_ key: String) -> [String: Any]? {
        guard let store = store else { return nil }
        return SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any]
    }

    private func currentSignature() -> NetworkSignature {
        NetworkSignature(ipv4: value(SystemEvents.networkKeys[0]), ipv6: value(SystemEvents.networkKeys[1]),
                         dns: value(SystemEvents.networkKeys[2]), proxies: value(SystemEvents.networkKeys[3]))
    }

    private func currentConsoleUID() -> uid_t? {
        var uid: uid_t = 0
        guard SCDynamicStoreCopyConsoleUser(store, &uid, nil) != nil else { return nil }
        return uid
    }

    // MARK: Routes

    /// The routing socket, read on the core queue. Every message is read; one that can move
    /// traffic starts a reading of the facts after `routeSettle`, and the ones that follow before
    /// it starts join it (a reading under way is followed by one more, `refreshFacts`). Whether the
    /// lock holds is then decided from the facts, as after any other reading; `lastChange` (the
    /// fast thaw's change) stays with the keys above.
    private func startRoutes() {
        let socketFD = socket(AF_ROUTE, SOCK_RAW, AF_UNSPEC)
        guard socketFD >= 0 else {
            helper.log.write("route notices are not available")
            return
        }
        guard fcntl(socketFD, F_SETFL, fcntl(socketFD, F_GETFL, 0) | O_NONBLOCK) == 0 else {
            close(socketFD)
            helper.log.write("route notices could not be set up")
            return
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: socketFD, queue: helper.core)
        source.setEventHandler { [weak self] in self?.readRoutes(socketFD) }
        source.setCancelHandler { close(socketFD) }
        source.resume()
        routes = source
    }

    /// Called on the core queue.
    private func readRoutes(_ socketFD: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var moved = false
        // One message per read, until none is left or a few hundred were read: the source fires
        // again for the rest, and the core queue is not held by a storm of them.
        for _ in 0..<256 {
            let count = buffer.withUnsafeMutableBytes { read(socketFD, $0.baseAddress, $0.count) }
            if count > 0 {
                if !moved && RouteMessage.movesTraffic(buffer[0..<count]) { moved = true }
                continue
            }
            if count < 0 && errno == EINTR { continue }
            // Messages the socket had no room for (ENOBUFS) may have been ones that count.
            if count < 0 && errno == ENOBUFS { moved = true; continue }
            break
        }
        // 0.4.6: the tunnel guard looks at once (a tunnel that went down takes the block back
        // without waiting for the routes to settle); it reads the route itself.
        if moved { helper.considerTunnelGuard("the routes changed") }
        guard moved, !routeReadingPending else { return }
        routeReadingPending = true
        let uptime = ProcessInfo.processInfo.systemUptime
        let delay = max(SystemEvents.routeSettle, lastRouteReading + SystemEvents.routeGap - uptime)
        helper.core.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self else { return }
            self.routeReadingPending = false
            self.lastRouteReading = ProcessInfo.processInfo.systemUptime
            self.helper.refreshFacts("routes")
        }
    }

    // MARK: The zone link

    /// Through the Darwin notify center (as experiment E2/E3's watcher received it), registered
    /// from the main thread, whose run loop the daemon runs. The one second timer reads the link
    /// too, so a notice that does not come only makes the guard a second slower.
    private func startZoneNotification() {
        let observer = Unmanaged.passUnretained(self).toOpaque()
        DispatchQueue.main.async {
            let callback: CFNotificationCallback = { _, observer, _, _, _ in
                guard let observer = observer else { return }
                Unmanaged<SystemEvents>.fromOpaque(observer).takeUnretainedValue().zoneLinkChanged()
            }
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), observer, callback,
                                            "com.apple.system.timezone" as CFString, nil, .deliverImmediately)
        }
    }

    private func zoneLinkChanged() {
        helper.core.async { [weak self] in
            guard let helper = self?.helper else { return }
            helper.linkText = RootFiles.linkText(ZoneWriting.localtime)
            helper.reconcile(helper.transition ? nil : "the zone link changed")
        }
    }
}
