import Foundation
@testable import ZCCore

// The helper's requests under the names the tests written for protocol 1 use. Protocol 2 wraps
// every administrative request with an administrator's authorisation (`HelperRequest.admin`) and
// gives the heartbeat the agent's whole report; these build the same requests with an
// authorisation of the right form, and a report that carries nothing but the version, so that
// those tests go on checking what they were written for. The wire form of protocol 2 itself, and
// what an authorisation of the wrong form gets, are checked in HelperProtocolTests.

extension HelperRequest {
    /// 32 bytes, the length of an `AuthorizationExternalForm`; what they mean is authd's to say.
    static let testAuthorization = AdminAuthorization(externalForm: Data(repeating: 7, count: AdminAuthorization.externalFormLength))

    static func setProtected(_ apps: [ProtectedApp]) -> HelperRequest { .admin(.setProtected(apps), authorization: testAuthorization) }
    static func setEnabled(_ on: Bool) -> HelperRequest { .admin(.setEnabled(on), authorization: testAuthorization) }
    static func manualZone(_ zone: ZoneID?) -> HelperRequest { .admin(.manualZone(zone), authorization: testAuthorization) }
    static func applyFixes(_ fixes: [FixID]) -> HelperRequest { .admin(.applyFixes(fixes), authorization: testAuthorization) }
    static var restoreAll: HelperRequest { .admin(.restoreAll, authorization: testAuthorization) }
    static func heartbeat(agentVersion: String) -> HelperRequest { .heartbeat(AgentReport(version: agentVersion, exit: .unconfirmed)) }
}

extension HelperStatus {
    /// The status of a record with a lock that is not frozen and an exit not confirmed.
    init(record: HelperRecord) {
        self.init(record: record, lock: LockState(frozen: false, since: 0), exit: .unconfirmed, fixes: [:], cannotHide: [])
    }
}
