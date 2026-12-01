import Darwin
import Foundation
import ZCCore

/// Which processes listen on a port of this Mac, read with libproc (`proc_listallpids`,
/// `proc_pidinfo(PROC_PIDLISTFDS)`, `proc_pidfdinfo(PROC_PIDFDSOCKETINFO)`; structures as in
/// XNU bsd/sys/proc_info.h). The kernel shows a process's descriptors only to its own user and to
/// root, so this is the helper's tool: run as the user it finds the user's own processes only.
///
/// Used to tell whether the DNS server on a loopback address (what the environment check calls
/// "a program on this Mac") is the VPN client's core.
public enum SocketOwners {
    public struct Listener: Equatable, Sendable {
        public var pid: Int32
        /// The executable's file name (never its path: paths name the user).
        public var name: String
        /// Whether the executable is a VPN client's core ZoneCloak knows.
        public var isClientCore: Bool
        public var udp: Bool
        /// The local address as text: "127.0.0.1", "0.0.0.0", "::1", "::".
        public var address: String
    }

    public static func listeners(port: UInt16) -> [Listener] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(estimate) + 64)
        let listed = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard listed > 0 else { return [] }
        var found: [Listener] = []
        for pid in pids.prefix(Int(listed)) where pid > 0 {
            for socket in sockets(of: pid) where socket.port == port {
                let path = executablePath(pid)
                let name = path.map { ($0 as NSString).lastPathComponent } ?? ""
                found.append(Listener(pid: pid, name: name, isClientCore: isClientCore(path: path, name: name),
                                      udp: socket.udp, address: socket.address))
            }
        }
        return found
    }

    /// A core ZoneCloak's client catalogue names (by kernel name), or any executable inside a
    /// known client's app bundle.
    static func isClientCore(path: String?, name: String) -> Bool {
        if ClientCatalog.wantsCommandLine(processName: String(name.prefix(16))) { return true }
        // ClashX Meta's core is named after its helper and lives outside the app bundle.
        if name.hasPrefix("com.metacubex.ClashX.ProxyConfigHelper") { return true }
        guard let path = path, let range = path.range(of: ".app/Contents/") else { return false }
        let bundle = String(path[..<range.lowerBound]) + ".app"
        guard let identifier = Bundle(path: bundle)?.bundleIdentifier else { return false }
        return ClientCatalog.all.contains { $0.bundleIDs.contains(identifier) }
    }

    private struct Bound {
        var port: UInt16
        var udp: Bool
        var address: String
    }

    /// The bound, not connected, internet sockets of one process: UDP sockets without a peer
    /// and TCP sockets in the listening state.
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
                guard internet.insi_fport == 0 else { continue }
                udp = info.psi.soi_protocol == Int32(IPPROTO_UDP)
                guard udp else { continue }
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

    private static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }
}
