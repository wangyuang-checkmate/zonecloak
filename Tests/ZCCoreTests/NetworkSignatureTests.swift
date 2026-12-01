import XCTest
@testable import ZCCore

/// The narrow "network changed" the helper goes by (WP2; spec v2 §2.4).
final class NetworkSignatureTests: XCTestCase {
    private let ipv4: [String: Any] = ["PrimaryInterface": "utun4", "Router": "198.18.0.1", "PrimaryService": "ABC", "Addresses": ["10.0.0.2"]]
    private let dns: [String: Any] = ["ServerAddresses": ["127.0.0.1"], "SearchDomains": ["lan"]]
    private let proxies: [String: Any] = ["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 7890, "ExceptionsList": ["*.local"]]

    func testOnlyTheRouteTheDNSServersAndTheProxyCount() {
        let base = NetworkSignature(ipv4: ipv4, ipv6: nil, dns: dns, proxies: proxies)
        var other = ipv4
        other["PrimaryService"] = "DEF"
        other["Addresses"] = ["10.0.0.3"]
        var domains = dns
        domains["SearchDomains"] = ["home"]
        var exceptions = proxies
        exceptions["ExceptionsList"] = [String]()
        XCTAssertEqual(NetworkSignature(ipv4: other, ipv6: nil, dns: domains, proxies: exceptions), base)

        var moved = ipv4
        moved["PrimaryInterface"] = "en0"
        XCTAssertNotEqual(NetworkSignature(ipv4: moved, ipv6: nil, dns: dns, proxies: proxies), base)
        var router = ipv4
        router["Router"] = "192.0.2.1"
        XCTAssertNotEqual(NetworkSignature(ipv4: router, ipv6: nil, dns: dns, proxies: proxies), base)
        XCTAssertNotEqual(NetworkSignature(ipv4: ipv4, ipv6: nil, dns: ["ServerAddresses": ["192.0.2.53"]], proxies: proxies), base)
        var off = proxies
        off["HTTPEnable"] = 0
        XCTAssertNotEqual(NetworkSignature(ipv4: ipv4, ipv6: nil, dns: dns, proxies: off), base)
        XCTAssertNotEqual(NetworkSignature(ipv4: ipv4, ipv6: ["PrimaryInterface": "en0", "Router": "fe80::1"], dns: dns, proxies: proxies), base)
        XCTAssertNotEqual(NetworkSignature(ipv4: nil, ipv6: nil, dns: dns, proxies: proxies), base)
    }

    func testTheSignatureNamesNoAddress() {
        let text = "\(NetworkSignature(ipv4: ipv4, ipv6: nil, dns: dns, proxies: proxies))"
        XCTAssertFalse(text.contains("198.18"))
        XCTAssertFalse(text.contains("127.0.0.1"))
        XCTAssertFalse(text.contains("utun"))
    }
}
