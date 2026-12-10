import CoreLocation
import Darwin
import Foundation
import SystemConfiguration
import ZCCore
import ZCMac

/// What the helper reads about this Mac as root, off the core queue (spec v2 §3):
/// - the environment check's facts (`EnvironmentProbe.collect()`, the same reading the window's
///   check makes, here as root): where traffic, IPv6 and DNS leave, the automatic time zone (timed's
///   own preferences, readable by root only);
/// - who answers DNS on this Mac (the sockets on port 53, `ClientIdentity`);
/// - Location Services as locationd's preferences say, for the lock (the agent's reading comes
///   first when it has one: that is the effect). The fixes, their restore and the self-test read
///   them with CoreLocation behind the file (`locationServicesReading`).
/// It is read at the start, after every change of the network or a wake, after a zone write, and
/// every ten seconds; a reading that does not come back within a minute counts as not known.
extension Helper {
    func refreshFacts(_ why: String) {
        dispatchPrecondition(condition: .onQueue(core))
        guard mode == .daemon else { return }
        if factsRunning {
            // A reading that has not come back within a minute is stuck (a tool that does not
            // end): it is given up, and the next one runs on a queue of its own.
            guard let started = factsStartedAt, clock.now() - started > HelperLoop.environmentMaxAge else {
                factsAgain = true
                return
            }
            log.write("the environment reading is stuck: starting over")
            factsQueue = DispatchQueue(label: "dev.lumen.helper.facts")
        }
        factsRunning = true
        factsStartedAt = clock.now()
        factsGeneration += 1
        let generation = factsGeneration
        factsQueue.async { [self] in
            let facts = EnvironmentProbe.collect()
            let environment = HelperEnvironment(facts: facts)
            // The servers this reading is about: the agent's fake-IP word counts only while it was
            // probed under these (`HelperLoop.probedFakeIP`).
            let servers = Helper.dnsServers()
            let listeners = ResolverSockets.listeners()
            let resolver = ClientIdentity.resolverOwnerIsClient(resolvers: servers, listeners: listeners)
            // A VPN with its own daemon (0.4.0): root's daemon, from where only root can have
            // installed it, and whether it alone takes the queries (`DaemonVPNHelperFacts`).
            let daemonVPN = DaemonVPNHelperFacts(table: DaemonCandidates.rootProcesses(), resolvers: servers, listeners: listeners,
                                                 stat: RootFiles.ownership)
            let location = Helper.locationServicesFromFile()
            core.async {
                guard generation == self.factsGeneration else { return }
                self.environment = (environment, self.clock.now())
                self.readDNSServers = servers
                self.resolverOwnerIsClient = resolver
                self.resolverListeners = listeners
                self.daemonVPN = daemonVPN
                self.locationServicesFile = location
                self.factsRunning = false
                self.reconcile(nil)
                if self.fixesAtStart {
                    self.fixesAtStart = false
                    self.runFixes(reason: "the helper started", scope: .start)
                }
                self.considerIPv6(environment)
                // The system DNS fix (0.4.4) looks at every reading: the tunnel or its resolver
                // gone puts its settings back at once.
                self.considerDNSFollow("a reading of the network")
                // The region fix (0.4.5) too: a new exit's country is set on the next reading
                // (reading the facts runs no tool; a load is tried at most every ten minutes).
                self.considerDeviceRegion("a reading of the network")
                // The kept lease (0.4.5) looks at every reading too: a change of network gives
                // the service back to DHCP at once. The router block at a change of the network.
                self.considerLeasePin("a reading of the network")
                if !self.routerBlockLooked || self.events?.signature != self.routerBlockLookedAt {
                    self.considerRouterBlock("a change of the network")
                }
                // 0.4.6: the tunnel guard at every reading (the tunnel gone takes it back, its
                // confirmation window is judged), and Wi-Fi off (the wired network).
                self.considerTunnelGuard("a reading of the network")
                self.considerWiFiPower("a reading of the network")
                if self.factsAgain {
                    self.factsAgain = false
                    self.refreshFacts("again")
                }
            }
        }
    }

    /// The system's DNS servers (`State:/Network/Global/DNS`, as EnvironmentProbe reads them). The
    /// agent reads the same key around its fake-IP probe (`AgentReads.probeDNS`) and the two lists
    /// are compared by their digest: both must read this key, in this form, and give an empty list
    /// when there is none.
    static func dnsServers() -> [String] {
        guard let store = SCDynamicStoreCreate(nil, HelperNames.label as CFString, nil, nil),
              let value = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any],
              let servers = value["ServerAddresses"] as? [String] else { return [] }
        return servers
    }

    /// Location Services as the fixes, their restore and the self-test read them
    /// (`HelperFixes.locationReading`): locationd's own preferences, and where those cannot be
    /// read, CoreLocation as the helper's process sees it, so that the fix records an original and
    /// is attempted either way (field review HELPER-SIP-1). Blocking: CoreLocation asks locationd,
    /// which is why it is never asked on the core queue.
    static func locationServicesReading() -> Bool? {
        HelperFixes.locationReading(file: locationServicesFromFile(), coreLocation: CLLocationManager.locationServicesEnabled())
    }

    /// The identifier CFPreferences names this Mac's ByHost files with
    /// (`SystemPrefsParse.byHostIdentifier`), from the host UUID `gethostuuid()` gives, which is
    /// what CF itself asks (CF-1153.18 CFPreferences.c, `_CFGetHostUUIDString`); `nil` when it gives
    /// none. CF waits without a limit; the helper waits five seconds at most, though the platform
    /// UUID is there long before any daemon runs.
    static func byHostIdentifier() -> String? {
        var bytes = [UInt8](repeating: 0, count: 16)
        var wait = timespec(tv_sec: 5, tv_nsec: 0)
        guard gethostuuid(&bytes, &wait) == 0 else { return nil }
        return SystemPrefsParse.byHostIdentifier(hostUUID: bytes)
    }

    /// Location Services from locationd's host preferences: `nil` when they cannot be read. The
    /// file is this Mac's own by the identifier CF names it with: a Mac may hold other hosts' files
    /// beside it, and then none was chosen (field review CI-2). [需核实: the key on 27.3]
    static func locationServicesFromFile() -> Bool? {
        let folder = SystemPrefsParse.locationdPreferences
        let listing = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        guard let name = SystemPrefsParse.locationdFile(listing: listing, hostID: byHostIdentifier()) else { return nil }
        let path = folder + "/" + name
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = Darwin.stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= 1 << 20,
              let data = RootFiles.readAll(descriptor, limit: 1 << 20),
              let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] else {
            return nil
        }
        return SystemPrefsParse.locationServices(plist)
    }
}

/// The processes that could be a catalogued VPN's daemon, for `DaemonVPNHelperFacts` (0.4.0):
/// root's (real and effective user), whose kernel name is the start of a catalogued daemon's file
/// name (MAXCOMLEN), with the path of their program. Only those paths are read: the table holds
/// hundreds of root processes, and one sysctl gives the names.
enum DaemonCandidates {
    static func rootProcesses() -> [ProcessEntry] {
        let names = ClientCatalog.daemonVPNs.compactMap { $0.daemon.map { ($0.daemonPath as NSString).lastPathComponent } }
        guard !names.isEmpty, let raw = ProcessTable.list() else { return [] }
        return raw.compactMap { process in
            guard process.uid == 0, process.realUID == 0, !process.name.isEmpty,
                  names.contains(where: { $0.hasPrefix(process.name) }) else { return nil }
            return ProcessEntry(pid: process.pid, ppid: process.ppid, uid: process.uid, executablePath: ProcessTable.path(process.pid),
                                name: process.name, startTime: process.start, coalition: nil)
        }
    }
}

/// The sockets bound on port 53 of this Mac, with their process's owner and whether its program is
/// the VPN client's (`ClientIdentity.isClientCode`). Read with libproc as SocketOwners does
/// (`proc_listallpids`, `PROC_PIDLISTFDS`, `PROC_PIDFDSOCKETINFO`; xnu bsd/sys/proc_info.h); as root
/// every process's sockets are visible.
enum ResolverSockets {
    static func listeners(port: UInt16 = 53) -> [ResolverListener] {
        var found: [ResolverListener] = []
        for pid in ProcessCoalitions.allPids() {
            let bound = sockets(of: pid).filter { $0.port == port }
            guard !bound.isEmpty, let state = ProcessTable.runState(pid) else { continue }
            let path = ProcessTable.path(pid)
            let client = ClientIdentity.isClientCode(executable: path, bundleID: { RootFiles.bundleInfo($0).identifier },
                                                     stat: RootFiles.ownership)
            // A VPN's own daemon (0.4.0): the catalogued program, installed where only root can
            // have put it, run by root as both its real and its effective user.
            let daemon = state.uid == 0 && state.realUID == 0 && ClientIdentity.isDaemonVPNCode(executable: path, stat: RootFiles.ownership)
            for socket in bound {
                found.append(ResolverListener(pid: pid, uid: state.uid, address: socket.address, udp: socket.udp, isClientCode: client,
                                              isDaemonVPN: daemon))
            }
        }
        return found
    }

    private struct Bound {
        var port: UInt16
        var udp: Bool
        var address: String
    }

    /// The bound, not connected, internet sockets of one process: UDP sockets without a peer and
    /// TCP sockets in the listening state.
    private static func sockets(of pid: Int32) -> [Bound] {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 16)
        let filled = descriptors.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard filled > 0 else { return [] }
        var found: [Bound] = []
        for descriptor in descriptors.prefix(Int(filled) / stride) where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.stride)
            let got = withUnsafeMutableBytes(of: &info) {
                proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, $0.baseAddress, size)
            }
            guard got == size else { continue }
            let kind = Int(info.psi.soi_kind)
            let internet: in_sockinfo
            let udp: Bool
            if kind == Int(SOCKINFO_TCP) {
                guard info.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
                internet = info.psi.soi_proto.pri_tcp.tcpsi_ini
                udp = false
            } else if kind == Int(SOCKINFO_IN) {
                internet = info.psi.soi_proto.pri_in
                guard internet.insi_fport == 0, info.psi.soi_protocol == Int32(IPPROTO_UDP) else { continue }
                udp = true
            } else {
                continue
            }
            let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: internet.insi_lport))
            found.append(Bound(port: port, udp: udp, address: address(internet)))
        }
        return found
    }

    private static func address(_ info: in_sockinfo) -> String {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if Int32(info.insi_vflag) & Int32(INI_IPV4) != 0 {
            var value = info.insi_laddr.ina_46.i46a_addr4
            guard inet_ntop(AF_INET, &value, &buffer, socklen_t(buffer.count)) != nil else { return "" }
        } else {
            var value = info.insi_laddr.ina_6
            guard inet_ntop(AF_INET6, &value, &buffer, socklen_t(buffer.count)) != nil else { return "" }
        }
        return String(cString: buffer)
    }
}
