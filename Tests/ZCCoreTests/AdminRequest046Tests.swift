import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6: the two new administrative requests (the tunnel guard's captive-login pause, Chrome's
/// remembered-country reset), their strict wire form, who may ask, and which helper gets them.
final class AdminRequest046Tests: XCTestCase {
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo"])
    private let home = "/Users/someone"
    private let auth = AdminAuthorization(externalForm: Data(repeating: 7, count: AdminAuthorization.externalFormLength))

    private func decode(_ text: String) throws -> HelperRequest {
        try JSONDecoder().decode(HelperRequest.self, from: Data(text.utf8))
    }

    func testTheNewRequestsAreStrictOnTheWire() throws {
        for request in [AdminRequest.pauseTunnelGuard(minutes: 5), .pauseTunnelGuard(minutes: 0), .resetBrowserCountry(.chrome)] {
            let wire = HelperRequest.admin(request, authorization: auth)
            let read = try JSONDecoder().decode(HelperRequest.self, from: JSONEncoder().encode(wire))
            XCTAssertEqual(read, wire)
            XCTAssertNoThrow(try read.validate(catalog: catalog, userHome: home))
        }
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(
            HelperRequest.admin(.pauseTunnelGuard(minutes: 5), authorization: auth))) as? [String: Any])
        XCTAssertEqual(object["request"] as? String, "pauseTunnelGuard")
        XCTAssertEqual(object["minutes"] as? Int, 5)
        XCTAssertEqual(Set(object.keys), ["request", "minutes", "authorization"])
        // Missing, extra, of another type, unknown: refused.
        XCTAssertThrowsError(try decode(#"{"request": "pauseTunnelGuard"}"#))
        XCTAssertThrowsError(try decode(#"{"request": "pauseTunnelGuard", "minutes": 5, "extra": 1}"#))
        XCTAssertThrowsError(try decode(#"{"request": "pauseTunnelGuard", "minutes": "5"}"#))
        XCTAssertThrowsError(try decode(#"{"request": "pauseTunnelGuard", "minutes": 5.5}"#))
        XCTAssertThrowsError(try decode(#"{"request": "resetBrowserCountry"}"#))
        XCTAssertThrowsError(try decode(#"{"request": "resetBrowserCountry", "browser": "firefox"}"#), "no Firefox reset: not established")
        XCTAssertThrowsError(try decode(#"{"request": "resetBrowserCountry", "browser": "edge"}"#))
        XCTAssertThrowsError(try decode(#"{"request": "resetBrowserCountry", "browser": "chrome", "profile": "Default"}"#))
        // Out of range: decoded, refused by validation (5 minutes, at most 15; 0 ends the pause).
        for minutes in [-1, 16, 1_000_000] {
            let request = HelperRequest.admin(.pauseTunnelGuard(minutes: minutes), authorization: auth)
            XCTAssertThrowsError(try request.validate(catalog: catalog, userHome: home), "\(minutes)")
        }
        // Without an authorisation: stopped before the fields are read.
        let bare = HelperRequest.admin(.resetBrowserCountry(.chrome), authorization: .absent)
        XCTAssertThrowsError(try bare.validate(catalog: catalog, userHome: home)) { error in
            XCTAssertEqual(error as? HelperMessageError, .authorization)
        }
        XCTAssertEqual("\(HelperRequest.admin(.pauseTunnelGuard(minutes: 5), authorization: auth))", "pause the tunnel guard")
        XCTAssertEqual("\(HelperRequest.admin(.resetBrowserCountry(.chrome), authorization: auth))", "reset a browser's remembered country")
    }

    func testBothNeedAnAdministrator() {
        let record = HelperRecord()
        for request in [AdminRequest.pauseTunnelGuard(minutes: 5), .pauseTunnelGuard(minutes: 0), .resetBrowserCountry(.chrome)] {
            // The pause loosens protection; the reset changes the user's own data.
            XCTAssertEqual(HelperPolicy.classify(request, record: record, wantedFixes: []), .administrator)
            XCTAssertFalse(request.canBeFree)
            XCTAssertEqual(HelperPolicy.admit(request, authorization: .absent, record: record, wantedFixes: []), .needsAuthorization)
            XCTAssertEqual(AdminSend.first(for: request), .authorized)
            var copy = record
            guard case .askAuthd(let ticket) = HelperPolicy.admit(request, authorization: auth, record: record, wantedFixes: []) else {
                return XCTFail("authd decides")
            }
            XCTAssertEqual(HelperPolicy.commit(ticket, record: &copy, wantedFixes: []), .refused, "never a password-free commit")
        }
    }

    func testTheyGoOnlyToAHelperThatKnowsThem() {
        for request in [AdminRequest.pauseTunnelGuard(minutes: 5), .resetBrowserCountry(.chrome)] {
            XCTAssertFalse(FixVersions.helperKnowsRequest(request, version: "0.4.5"))
            XCTAssertTrue(FixVersions.helperKnowsRequest(request, version: "0.4.6-dev"))
            XCTAssertTrue(FixVersions.helperKnowsRequest(request, version: nil))
        }
        XCTAssertFalse(FixVersions.helperKnowsRequest(.forgetWiFiNetworks(["x"]), version: "0.4.4"))
        XCTAssertTrue(FixVersions.helperKnowsRequest(.forgetWiFiNetworks(["x"]), version: "0.4.5"))
        XCTAssertTrue(FixVersions.helperKnowsRequest(.restoreAll, version: "0.3.0"))
        // A set of fixes that names one the helper does not know is never sent to it.
        XCTAssertFalse(FixVersions.helperKnowsRequest(.applyFixes([.locationServicesOff, .tunnelOutsideBlocked]), version: "0.4.5"))
        XCTAssertTrue(FixVersions.helperKnowsRequest(.applyFixes([.locationServicesOff, .neutralTimeServer]), version: "0.4.5"))
    }
}
