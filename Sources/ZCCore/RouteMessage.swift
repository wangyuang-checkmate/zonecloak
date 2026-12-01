import Foundation

/// The messages of the routing socket (route(4)) that can move where traffic goes, so that the
/// helper reads the network again at once instead of at its next periodic reading.
///
/// A client's TUN adds and removes its own routes (mihomo: 0/1 and 128/1 through its utun) without
/// changing the primary interface, so `State:/Network/Global/IPv4` says nothing when its core
/// stops; in z3 round 2 the freeze followed 8.5–8.9 s later, at the next periodic reading.
///
/// Relevant: a route added, deleted or changed, except the ones the link layer makes for a
/// neighbour (ARP, NDP) and the ones cloned for a destination in use (every UDP `connect`, the
/// helper's own route lookups among them, makes one); an address added to or removed from an
/// interface; an interface going up or down. Not relevant: lookups (`RTM_GET`, which every
/// `route get` broadcasts), misses, redirects, multicast memberships.
///
/// Message types, flags and the header's layout from xnu's bsd/net/route.h [已核实]:
/// `struct rt_msghdr { u_short rtm_msglen; u_char rtm_version; u_char rtm_type; u_short rtm_index;
/// int rtm_flags; ... }`, so the type is byte 3 and the flags the 32-bit word at byte 8 (after two
/// bytes of padding), in the machine's byte order (little-endian on every Mac ZoneCloak runs on).
/// The interface and address messages (`if_msghdr`, `ifa_msghdr`) share the first four bytes.
public enum RouteMessage {
    static let add: UInt8 = 0x1             // RTM_ADD
    static let delete: UInt8 = 0x2          // RTM_DELETE
    static let change: UInt8 = 0x3          // RTM_CHANGE
    static let newAddress: UInt8 = 0xc      // RTM_NEWADDR
    static let deletedAddress: UInt8 = 0xd  // RTM_DELADDR
    static let interfaceInfo: UInt8 = 0xe   // RTM_IFINFO

    static let linkLayer: UInt32 = 0x400        // RTF_LLINFO
    static let wasCloned: UInt32 = 0x2_0000     // RTF_WASCLONED

    /// Whether one message, as read from the socket, can move where traffic goes. A message too
    /// short to say is taken as one that can: a reading too many costs a few milliseconds, one
    /// too few leaves the apps running.
    public static func movesTraffic<Bytes: Collection>(_ message: Bytes) -> Bool where Bytes.Element == UInt8 {
        let bytes = Array(message)
        guard bytes.count >= 4 else { return true }
        switch bytes[3] {
        case add, delete, change:
            guard bytes.count >= 12 else { return true }
            let flags = UInt32(bytes[8]) | UInt32(bytes[9]) << 8 | UInt32(bytes[10]) << 16 | UInt32(bytes[11]) << 24
            return flags & (linkLayer | wasCloned) == 0
        case newAddress, deletedAddress, interfaceInfo:
            return true
        default:
            return false
        }
    }
}
