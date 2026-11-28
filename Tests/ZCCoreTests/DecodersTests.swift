import XCTest
@testable import ZCCore

/// The answers of the IP services as experiment S12 recorded them on a hosted runner, unchanged
/// except that the runner's own address was replaced by 203.0.113.7 (a documentation address).
/// These bodies are the only source for the formats the decoders read.
enum Recorded {
    /// https://whatismyip.akamai.com/ -> 200, text/html
    static let akamai = "203.0.113.7"

    /// https://checkip.amazonaws.com/ -> 200, text/plain;charset=UTF-8
    static let amazon = "203.0.113.7\n"

    /// https://www.cloudflare.com/cdn-cgi/trace -> 200, text/plain
    static let cloudflareTrace = "fl=464f180\nh=www.cloudflare.com\nip=203.0.113.7\nts=1795859118.000\nvisit_scheme=https\nuag=curl/8.7.1\ncolo=SJC\nsliver=none\nhttp=http/1.1\nloc=US\ntls=TLSv1.3\nsni=plaintext\nwarp=off\ngateway=off\nrbi=off\nkex=X25519MLKEM768\n"

    /// https://1.1.1.1/cdn-cgi/trace -> 200, text/plain
    static let cloudflareV4Literal = "fl=466f188\nh=1.1.1.1\nip=203.0.113.7\nts=1795859118.000\nvisit_scheme=https\nuag=curl/8.7.1\ncolo=SJC\nsliver=050-tier1\nhttp=http/1.1\nloc=US\ntls=TLSv1.3\nsni=off\nwarp=off\ngateway=off\nrbi=off\nkex=X25519MLKEM768\n"

    /// https://ipv4.icanhazip.com/ -> 200, text/plain
    static let icanhazipV4 = "203.0.113.7\n"

    /// https://api.ipify.org/ -> 200, text/plain
    static let ipify = "203.0.113.7"

    /// https://api.ipify.org/?format=json -> 200, application/json
    static let ipifyJson = #"{"ip":"203.0.113.7"}"#

    /// https://free.freeipapi.com/api/json/{ip} -> 200, application/json
    static let freeipapi = #"{"ipVersion":4,"ipAddress":"203.0.113.7","latitude":37.3387,"longitude":-121.885,"countryName":"United States","countryCode":"US","capital":"Washington D.C.","phoneCodes":[1],"timeZones":["America\/Adak","America\/Anchorage","America\/Boise","America\/Chicago","America\/Denver","America\/Detroit","America\/Indiana\/Indianapolis","America\/Indiana\/Knox","America\/Indiana\/Marengo","America\/Indiana\/Petersburg","America\/Indiana\/Tell_City","America\/Indiana\/Vevay","America\/Indiana\/Vincennes","America\/Indiana\/Winamac","America\/Juneau","America\/Kentucky\/Louisville","America\/Kentucky\/Monticello","America\/Los_Angeles","America\/Menominee","America\/Metlakatla","America\/New_York","America\/Nome","America\/North_Dakota\/Beulah","America\/North_Dakota\/Center","America\/North_Dakota\/New_Salem","America\/Phoenix","America\/Sitka","America\/Yakutat","Pacific\/Honolulu"],"zipCode":"78205","cityName":"San Jose","regionName":"California","regionCode":"CA","continent":"Americas","continentCode":"AM","currencies":["USD","USN","USS"],"languages":["en"],"asn":"8075","asnOrganization":"Microsoft Corporation","isProxy":false}"#

    /// https://get.geojs.io/v1/ip/geo/{ip}.json -> 200, application/json
    static let geojs = #"{"accuracy":20,"area_code":"0","asn":8075,"city":"San Jose","continent_code":"NA","country":"United States","country_code":"US","country_code3":"USA","ip":"203.0.113.7","latitude":"37.3388","longitude":"-121.8916","organization":"AS8075 Microsoft Corporation","organization_name":"Microsoft Corporation","region":"California","timezone":"America\/Los_Angeles"}"# + "\n"

    /// https://ipapi.co/{ip}/json/ -> 429, application/json
    static let ipapi = #"{"reason": "RateLimited", "message": "Please sign up for a paid plan at https://ipapi.co/pricing or contact us for a trial account", "wait": 1.0, "error": true}"#

    /// https://ipinfo.io/{ip}/json -> 200, application/json
    static let ipinfo = #"""
        {
          "ip": "203.0.113.7",
          "city": "San Jose",
          "region": "California",
          "country": "US",
          "loc": "37.3394,-121.8950",
          "org": "AS8075 Microsoft Corporation",
          "postal": "95110",
          "timezone": "America/Los_Angeles",
          "readme": "https://ipinfo.io/missingauth"
        }
        """#

    /// https://ipwho.is/{ip} -> 200, application/json; charset=utf-8
    static let ipwho = #"""
        {
            "ip": "203.0.113.7",
            "success": true,
            "type": "IPv4",
            "continent": "North America",
            "continent_code": "NA",
            "country": "United States",
            "country_code": "US",
            "region": "California",
            "region_code": "CA",
            "city": "San Jose",
            "latitude": 37.3393854,
            "longitude": -121.894959,
            "is_eu": false,
            "postal": "95025",
            "calling_code": "1",
            "capital": "Washington D.C.",
            "borders": "CA,MX",
            "flag": {
                "img": "https://cdn.ipwhois.io/flags/us.svg",
                "emoji": "🇺🇸",
                "emoji_unicode": "U+1F1FA U+1F1F8"
            },
            "connection": {
                "asn": 8075,
                "org": "Microsoft Corporation",
                "isp": "Microsoft Corporation",
                "domain": "microsoft.com"
            },
            "timezone": {
                "id": "America/Los_Angeles",
                "abbr": "PST",
                "is_dst": false,
                "offset": -28800,
                "utc": "-08:00"
            },
            "readme": "https://ipwhois.io/docs"
        }
        """#

    /// https://reallyfreegeoip.org/json/{ip} -> 403, text/html; charset=UTF-8 (the beginning of a challenge page)
    static let reallyfreegeoip = #"<!DOCTYPE html><html lang="en-US"><head><title>Just a moment...</title><meta http-equiv="Content-Type" content="text/h"#
}

final class DecodersTests: XCTestCase {

    private let exit = IPAddress("203.0.113.7")

    private func decode(_ kind: DecoderKind, _ body: String) -> Decoded? {
        Decoders.decode(kind, Data(body.utf8))
    }

    private func address(_ kind: DecoderKind, _ body: String) -> IPAddress? {
        if case .address(let address)? = decode(kind, body) { return address }
        return nil
    }

    private func zone(_ kind: DecoderKind, _ body: String) -> ZoneAnswer? {
        if case .zone(let answer)? = decode(kind, body) { return answer }
        return nil
    }

    private func list(_ body: String) -> ZoneListAnswer? {
        if case .zoneList(let answer)? = decode(.freeipapi, body) { return answer }
        return nil
    }

    // MARK: Kinds

    func testEveryKindHasItsRole() {
        XCTAssertEqual(DecoderKind.allCases.count, 7)
        XCTAssertEqual(DecoderKind.plainAddress.role, .echo)
        XCTAssertEqual(DecoderKind.cloudflareTrace.role, .echo)
        XCTAssertEqual(DecoderKind.jsonIP.role, .echo)
        XCTAssertEqual(DecoderKind.geojs.role, .zone)
        XCTAssertEqual(DecoderKind.ipinfo.role, .zone)
        XCTAssertEqual(DecoderKind.ipwhois.role, .zone)
        // The service that lists a whole country's zones can never decide a zone.
        XCTAssertEqual(DecoderKind.freeipapi.role, .zoneList)
    }

    // MARK: Echo, recorded

    func testPlainTextEchoAsRecorded() {
        XCTAssertNotNil(exit)
        for body in [Recorded.akamai, Recorded.amazon, Recorded.ipify, Recorded.icanhazipV4] {
            XCTAssertEqual(address(.plainAddress, body), exit, body.debugDescription)
        }
    }

    func testCloudflareTraceAsRecorded() {
        XCTAssertEqual(address(.cloudflareTrace, Recorded.cloudflareTrace), exit)
        XCTAssertEqual(address(.cloudflareTrace, Recorded.cloudflareV4Literal), exit)
    }

    func testJSONEchoAsRecorded() {
        XCTAssertEqual(address(.jsonIP, Recorded.ipifyJson), exit)
    }

    /// No IPv6 answer could be recorded: the runner had no IPv6. An IPv6 echo is assumed to come
    /// in the same three formats, with the address in IPv6 notation. 2001:db8::/32 is the
    /// documentation range.
    func testIPv6EchoInTheSameThreeFormats() {
        let expected = IPAddress("2001:db8:1234:5678::9")
        XCTAssertNotNil(expected)
        XCTAssertEqual(address(.plainAddress, "2001:db8:1234:5678::9\n"), expected)
        XCTAssertEqual(address(.plainAddress, "2001:0db8:1234:5678:0000:0000:0000:0009"), expected)
        XCTAssertEqual(address(.cloudflareTrace, "fl=466f188\nh=[2606:4700:4700::1111]\nip=2001:db8:1234:5678::9\nts=1795859118.000\nvisit_scheme=https\n"), expected)
        XCTAssertEqual(address(.jsonIP, #"{"ip":"2001:db8:1234:5678::9"}"#), expected)
        XCTAssertEqual(address(.plainAddress, "2001:db8:1234:5678::9\n")?.family, .ipv6)
        // A dual-stack server may spell an IPv4 client as an IPv4-mapped address: it is that IPv4 address.
        XCTAssertEqual(address(.plainAddress, "::ffff:203.0.113.7\n"), exit)
    }

    // MARK: Echo, damaged

    func testPlainTextEchoToleratesOnlyWhiteSpaceAroundTheAddress() {
        for body in ["203.0.113.7", "203.0.113.7\n", "203.0.113.7\r\n", "  203.0.113.7  ", "\n\t203.0.113.7 \r\n\n"] {
            XCTAssertEqual(address(.plainAddress, body), exit, body.debugDescription)
        }
        let bad = ["", " ", "\n", "203.0.113", "203.0.113.7.1", "203.0.113.7 203.0.113.7", "203.0.113.7\n203.0.113.8\n",
                   "ip=203.0.113.7", "203.0.113.7:443", "203.0.113.7 (San Jose)", "Your IP is 203.0.113.7",
                   "<html><body>203.0.113.7</body></html>", #"{"ip":"203.0.113.7"}"#, "203.0.113.7\u{00a0}",
                   "203.0.113.7\u{0000}", "0x7f.1", "unknown", Recorded.reallyfreegeoip, Recorded.ipapi,
                   Recorded.cloudflareTrace, Recorded.geojs]
        for body in bad {
            XCTAssertNil(decode(.plainAddress, body), body.debugDescription)
        }
    }

    func testPlainTextEchoWithBytesThatAreNotText() {
        XCTAssertNil(Decoders.decode(.plainAddress, Data([0xff, 0xfe, 0x32, 0x30, 0x33])))
        XCTAssertNil(Decoders.decode(.plainAddress, Data([0x32, 0x30, 0x33, 0x2e, 0x30, 0x2e, 0x31, 0x31, 0x33, 0x2e, 0x37, 0xc3])))
        XCTAssertNil(Decoders.decode(.plainAddress, Data()))
    }

    func testCloudflareTraceIgnoresEverythingButTheAddressLine() {
        let variants = [
            "ip=203.0.113.7",
            "ip=203.0.113.7\n",
            // Other order, other lines, other line endings.
            "warp=off\nip=203.0.113.7\nfl=1\n",
            "fl=464f180\r\nh=www.cloudflare.com\r\nip=203.0.113.7\r\nts=1795859118.000\r\n",
            "a line without an equals sign\n\n\nip=203.0.113.7\nsomething=new=in=a=later=version\n=\n",
            "  ip=203.0.113.7  \n",
            "ip= 203.0.113.7\n",
            // Said twice, and the same both times.
            "ip=203.0.113.7\nloc=US\nip=203.0.113.7\n",
            // Keys that merely look alike are other keys.
            "zip=94000\nipx=198.51.100.1\nip6=2001:db8::1\nip=203.0.113.7\nIP=198.51.100.2\n",
        ]
        for body in variants {
            XCTAssertEqual(address(.cloudflareTrace, body), exit, body.debugDescription)
        }
    }

    func testCloudflareTraceDamaged() {
        let bad = [
            "", "\n\n", "fl=464f180\nh=www.cloudflare.com\nts=1795859118.000\n",
            "ip=\n", "ip\n", "ip=unknown\n", "ip=203.0.113\n", "ip=203.0.113.7:443\n", "ip=203.0.113.7 extra\n",
            "IP=203.0.113.7\n", "ip:203.0.113.7\n", "h=ip=203.0.113.7\n",
            // Two different answers are no answer.
            "ip=203.0.113.7\nip=198.51.100.1\n",
            // One of two is not an address.
            "ip=203.0.113.7\nip=garbage\n",
            "203.0.113.7\n", Recorded.ipifyJson, Recorded.reallyfreegeoip, Recorded.ipapi, Recorded.ipinfo,
        ]
        for body in bad {
            XCTAssertNil(decode(.cloudflareTrace, body), body.debugDescription)
        }
    }

    func testJSONEchoDamaged() {
        XCTAssertEqual(address(.jsonIP, "  { \"extra\" : [1, 2, {\"ip\": \"198.51.100.1\"}],\n \"ip\" : \"203.0.113.7\" }\n"), exit)
        let bad = ["", "{}", "[]", "null", "\"203.0.113.7\"", #"["203.0.113.7"]"#, #"{"ip":null}"#, #"{"ip":203}"#,
                   #"{"ip":["203.0.113.7"]}"#, #"{"ip":" 203.0.113.7"}"#, #"{"ip":"203.0.113.7\n"}"#, #"{"ip":"203.0.113"}"#,
                   #"{"IP":"203.0.113.7"}"#, #"{"address":"203.0.113.7"}"#, #"{"ip":"203.0.113.7""#, #"{"ip":"203.0.113.7"} trailing"#,
                   "203.0.113.7", Recorded.ipapi, Recorded.reallyfreegeoip, Recorded.cloudflareTrace]
        for body in bad {
            XCTAssertNil(decode(.jsonIP, body), body.debugDescription)
        }
    }

    // MARK: Geolocation, recorded

    func testGeoJSAsRecorded() {
        XCTAssertEqual(zone(.geojs, Recorded.geojs), ZoneAnswer(zone: "America/Los_Angeles", asn: 8075, subject: exit))
    }

    func testIPInfoAsRecorded() {
        XCTAssertEqual(zone(.ipinfo, Recorded.ipinfo), ZoneAnswer(zone: "America/Los_Angeles", asn: 8075, subject: exit))
    }

    func testIPWhoisAsRecorded() {
        XCTAssertEqual(zone(.ipwhois, Recorded.ipwho), ZoneAnswer(zone: "America/Los_Angeles", asn: 8075, subject: exit))
    }

    func testFreeIPAPIAsRecorded() throws {
        let answer = try XCTUnwrap(list(Recorded.freeipapi))
        // Every zone of the country the address is in: 29 for the United States, in the order sent.
        XCTAssertEqual(answer.zones.count, 29)
        XCTAssertEqual(answer.zones.first, "America/Adak")
        XCTAssertEqual(answer.zones.last, "Pacific/Honolulu")
        XCTAssertTrue(answer.zones.contains("America/Los_Angeles"))
        XCTAssertTrue(answer.zones.contains("America/Indiana/Indianapolis"))
        XCTAssertTrue(answer.zones.allSatisfy(ZoneCatalog.isWellFormed))
        // Its "asn" is a string of digits.
        XCTAssertEqual(answer.asn, 8075)
        XCTAssertEqual(answer.subject, exit)
    }

    func testTheRecordedErrorBodiesDecodeWithNoDecoder() {
        // What the two services that are not used answered: a rate-limit notice and a challenge page.
        for kind in DecoderKind.allCases {
            XCTAssertNil(decode(kind, Recorded.ipapi), "\(kind)")
            XCTAssertNil(decode(kind, Recorded.reallyfreegeoip), "\(kind)")
        }
    }

    // MARK: Geolocation, damaged

    /// The same answer whatever the order of the fields, the white space and the unknown fields.
    func testGeolocationIsTolerantAboutTheRestOfTheBody() {
        let expected = ZoneAnswer(zone: "Europe/Berlin", asn: 64500, subject: IPAddress("198.51.100.20"))
        XCTAssertEqual(zone(.geojs, #"{"timezone":"Europe\/Berlin","ip":"198.51.100.20","asn":64500}"#), expected)
        XCTAssertEqual(zone(.geojs, "\n {\n\t\"new_field\": {\"timezone\": \"Asia/Tokyo\"},\n \"asn\" : 64500 ,\n \"timezone\" : \"Europe/Berlin\",\n \"ip\":\"198.51.100.20\", \"x\": [1, null, true] }\n\n"), expected)
        XCTAssertEqual(zone(.ipinfo, #"{"timezone":"Europe/Berlin","org":"AS64500 Example Net","ip":"198.51.100.20","later":1}"#), expected)
        XCTAssertEqual(zone(.ipwhois, #"{"timezone":{"utc":"+01:00","id":"Europe/Berlin"},"connection":{"isp":"x","asn":64500},"success":true,"ip":"198.51.100.20"}"#), expected)
    }

    func testAZoneMustHaveTheShapeRegionSlashCity() {
        let names = ["", "PST", "UTC", "GMT+8", "Etc/UTC", "Etc/GMT+8", "US/Pacific", "America", "America/", "/Los_Angeles",
                     "America/Los Angeles", " America/Los_Angeles", "America/Los_Angeles ", "america/los_angeles",
                     "America/Los_Angeles\n", "-08:00", "../etc/localtime", "America/Los_Angeles;x"]
        for name in names {
            let quoted = String(decoding: (try? JSONEncoder().encode(name)) ?? Data(), as: UTF8.self)
            XCTAssertFalse(quoted.isEmpty)
            XCTAssertNil(decode(.geojs, "{\"timezone\":\(quoted),\"asn\":8075}"), name.debugDescription)
            XCTAssertNil(decode(.ipinfo, "{\"timezone\":\(quoted),\"org\":\"AS8075 Example\"}"), name.debugDescription)
            XCTAssertNil(decode(.ipwhois, "{\"success\":true,\"timezone\":{\"id\":\(quoted)},\"connection\":{\"asn\":8075}}"), name.debugDescription)
        }
        // Syntax is all a decoder checks: whether this Mac knows the zone is decided later.
        XCTAssertEqual(zone(.geojs, #"{"timezone":"Europe/Nowhere"}"#)?.zone, "Europe/Nowhere")
    }

    func testGeoJSDamaged() {
        let bad = ["", "{}", "[]", "null", "garbage", #"{"asn":8075,"ip":"203.0.113.7"}"#, #"{"timezone":null,"asn":8075}"#,
                   #"{"timezone":8,"asn":8075}"#, #"{"timezone":["America/Los_Angeles"],"asn":8075}"#,
                   #"{"timezone":{"id":"America/Los_Angeles"},"asn":8075}"#, #"{"Timezone":"America/Los_Angeles"}"#,
                   #"[{"timezone":"America/Los_Angeles","asn":8075}]"#,
                   // Cut off in transit.
                   String(Recorded.geojs.dropLast(12)), String(Recorded.geojs.prefix(200)),
                   Recorded.cloudflareTrace, Recorded.amazon]
        for body in bad {
            XCTAssertNil(decode(.geojs, body), body.debugDescription)
        }
    }

    /// The zone is the answer; the network number and the address only add to it. When one of
    /// those is missing or not what it should be, it is simply not given.
    func testANetworkNumberIsAPositiveIntegerOrNotGiven() {
        func asn(_ field: String) -> UInt32? {
            let answer = zone(.geojs, "{\"timezone\":\"America/Los_Angeles\"\(field)}")
            XCTAssertEqual(answer?.zone, "America/Los_Angeles", field)
            return answer?.asn
        }
        XCTAssertEqual(asn(#","asn":8075"#), 8075)
        XCTAssertEqual(asn(#","asn":1"#), 1)
        XCTAssertEqual(asn(#","asn":4294967295"#), 4_294_967_295)
        XCTAssertEqual(asn(#","asn":"8075""#), 8075)
        XCTAssertNil(asn(""))
        for field in [#","asn":0"#, #","asn":-8075"#, #","asn":4294967296"#, #","asn":80.75"#, #","asn":null"#,
                      #","asn":true"#, #","asn":[8075]"#, #","asn":{"n":8075}"#, #","asn":"""#, #","asn":"AS8075""#,
                      #","asn":"8075 ""#, #","asn":"08075""#, #","asn":"0""#, #","asn":"-1""#, #","asn":"80 75""#,
                      #","asn":"99999999999""#, #","asn":"eight""#] {
            XCTAssertNil(asn(field), field)
        }
    }

    func testTheAddressAnAnswerIsAboutIsGivenOnlyWhenItParses() {
        XCTAssertEqual(zone(.geojs, #"{"timezone":"America/Los_Angeles","ip":"203.0.113.7"}"#)?.subject, exit)
        XCTAssertEqual(zone(.geojs, #"{"timezone":"America/Los_Angeles","ip":"2001:db8::1"}"#)?.subject, IPAddress("2001:db8::1"))
        for field in [#""#, #","ip":null"#, #","ip":7"#, #","ip":"""#, #","ip":"203.0.113""#, #","ip":"203.0.113.7 ""#, #","ip":["203.0.113.7"]"#] {
            let answer = zone(.geojs, "{\"timezone\":\"America/Los_Angeles\"\(field)}")
            XCTAssertEqual(answer?.zone, "America/Los_Angeles", field)
            XCTAssertNil(answer?.subject, field)
        }
    }

    func testIPInfoReadsTheNetworkNumberFromTheOrganisation() {
        func asn(_ org: String?) -> UInt32? {
            let field = org.map { ",\"org\":\"\($0)\"" } ?? ""
            let answer = zone(.ipinfo, "{\"timezone\":\"America/Los_Angeles\"\(field)}")
            XCTAssertEqual(answer?.zone, "America/Los_Angeles", org ?? "nil")
            return answer?.asn
        }
        XCTAssertEqual(asn("AS8075 Microsoft Corporation"), 8075)
        XCTAssertEqual(asn("AS64500 Example"), 64500)
        XCTAssertEqual(asn("AS8075"), 8075)
        XCTAssertEqual(asn("AS4294967295 Largest"), 4_294_967_295)
        for org in [nil, "", "Microsoft Corporation", "AS", "AS ", "AS 8075", "as8075 Example", "AS8075X Example",
                    "AS-8075 Example", "AS0 Example", "AS08075 Example", "AS4294967296 Example", " AS8075 Example",
                    "8075 Example", "ASN8075 Example", "AS8075\\tExample"] {
            XCTAssertNil(asn(org), org ?? "nil")
        }
        // Not a string at all.
        XCTAssertNil(zone(.ipinfo, #"{"timezone":"America/Los_Angeles","org":8075}"#)?.asn)
        XCTAssertEqual(zone(.ipinfo, #"{"timezone":"America/Los_Angeles","org":8075}"#)?.zone, "America/Los_Angeles")
    }

    func testIPInfoDamaged() {
        let withoutZone = Recorded.ipinfo.replacingOccurrences(of: "  \"timezone\": \"America/Los_Angeles\",\n", with: "")
        XCTAssertNotEqual(withoutZone, Recorded.ipinfo)
        let bad = ["", "{}", "garbage", withoutZone, #"{"timezone":"PST","org":"AS8075 Example"}"#, #"{"timezone":-8}"#,
                   #"{"timezone":{"id":"America/Los_Angeles"}}"#, String(Recorded.ipinfo.dropLast(1)),
                   String(Recorded.ipinfo.prefix(150)), Recorded.amazon, Recorded.cloudflareTrace]
        for body in bad {
            XCTAssertNil(decode(.ipinfo, body), body.debugDescription)
        }
    }

    func testIPWhoisNeedsASuccessfulLookup() {
        let good = ZoneAnswer(zone: "America/Los_Angeles", asn: 8075, subject: exit)
        // A lookup marked as failed is not an answer, whatever else the body carries.
        for flag in ["false", "null", "0", "1", "\"true\"", "\"yes\"", "[true]"] {
            let body = Recorded.ipwho.replacingOccurrences(of: "\"success\": true", with: "\"success\": \(flag)")
            XCTAssertNotEqual(body, Recorded.ipwho)
            XCTAssertNil(decode(.ipwhois, body), flag)
        }
        XCTAssertNil(decode(.ipwhois, #"{"ip":"203.0.113.7","success":false,"message":"anything"}"#))
        // Without the mark, the zone still has to be there in the recorded shape.
        let unmarked = Recorded.ipwho.replacingOccurrences(of: "    \"success\": true,\n", with: "")
        XCTAssertNotEqual(unmarked, Recorded.ipwho)
        XCTAssertEqual(zone(.ipwhois, unmarked), good)
    }

    func testIPWhoisDamaged() {
        let bad = ["", "{}", "garbage", #"{"success":true}"#, #"{"success":true,"timezone":"America/Los_Angeles"}"#,
                   #"{"success":true,"timezone":{}}"#, #"{"success":true,"timezone":{"abbr":"PST","utc":"-08:00"}}"#,
                   #"{"success":true,"timezone":{"id":null}}"#, #"{"success":true,"timezone":{"id":-28800}}"#,
                   #"{"success":true,"timezone":{"id":"PST"}}"#, #"{"success":true,"timezone":[{"id":"America/Los_Angeles"}]}"#,
                   #"{"success":true,"timezone":null}"#, String(Recorded.ipwho.dropLast(1)), String(Recorded.ipwho.prefix(400)),
                   Recorded.geojs, Recorded.ipinfo]
        for body in bad {
            XCTAssertNil(decode(.ipwhois, body), body.debugDescription)
        }
    }

    func testIPWhoisNetworkNumber() {
        func asn(_ connection: String) -> UInt32? {
            let answer = zone(.ipwhois, "{\"success\":true,\"timezone\":{\"id\":\"America/Los_Angeles\"}\(connection)}")
            XCTAssertEqual(answer?.zone, "America/Los_Angeles", connection)
            return answer?.asn
        }
        XCTAssertEqual(asn(#","connection":{"asn":8075,"org":"x"}"#), 8075)
        XCTAssertEqual(asn(#","connection":{"asn":"8075"}"#), 8075)
        for connection in ["", #","connection":null"#, #","connection":8075"#, #","connection":[]"#, #","connection":{}"#,
                           #","connection":{"asn":0}"#, #","connection":{"asn":"AS8075"}"#, #","asn":8075"#] {
            XCTAssertNil(asn(connection), connection)
        }
    }

    func testFreeIPAPIKeepsOnlyZoneNames() throws {
        let mixed = #"{"ipAddress":"203.0.113.7","asn":"8075","timeZones":["America\/Chicago","UTC",7,null,{"id":"America/Denver"},["America/Boise"],"Etc/GMT+8","America/Chicago","  ","America/New_York",true]}"#
        let answer = try XCTUnwrap(list(mixed))
        XCTAssertEqual(answer.zones, ["America/Chicago", "America/New_York"])
        XCTAssertEqual(answer.asn, 8075)
        XCTAssertEqual(answer.subject, exit)
        // Tolerant about the rest: other order, a number for the network, no address.
        XCTAssertEqual(list(#"{"later":{"timeZones":[]},"asn":8075,"timeZones":["Asia/Tokyo"]}"#),
                       ZoneListAnswer(zones: ["Asia/Tokyo"], asn: 8075, subject: nil))
        XCTAssertEqual(list(#"{"timeZones":["Asia/Tokyo"],"asn":"AS8075"}"#), ZoneListAnswer(zones: ["Asia/Tokyo"]))
    }

    func testFreeIPAPIDamaged() {
        let bad = ["", "{}", "[]", "garbage", #"{"asn":"8075","ipAddress":"203.0.113.7"}"#, #"{"timeZones":[]}"#,
                   #"{"timeZones":null}"#, #"{"timeZones":"America/Chicago"}"#, #"{"timeZones":{"0":"America/Chicago"}}"#,
                   #"{"timeZones":["UTC","GMT+8",5,null]}"#, #"{"timezones":["America/Chicago"]}"#,
                   #"{"timeZone":"America/Chicago"}"#, String(Recorded.freeipapi.dropLast(1)),
                   String(Recorded.freeipapi.prefix(300)), Recorded.geojs, Recorded.ipwho, Recorded.amazon]
        for body in bad {
            XCTAssertNil(decode(.freeipapi, body), body.debugDescription)
        }
    }

    // MARK: Size

    func testABodyBeyondTheCapIsNotLookedAt() {
        let padding = String(repeating: " ", count: Decoders.maxBodyBytes)
        XCTAssertNil(decode(.plainAddress, "203.0.113.7" + padding))
        XCTAssertNil(decode(.cloudflareTrace, "ip=203.0.113.7\n" + padding))
        XCTAssertNil(decode(.jsonIP, Recorded.ipifyJson + padding))
        XCTAssertNil(decode(.geojs, Recorded.geojs + padding))
        XCTAssertNil(decode(.freeipapi, Recorded.freeipapi + padding))
        // Right at the cap it still is.
        let fill = String(repeating: " ", count: Decoders.maxBodyBytes - Recorded.geojs.utf8.count)
        XCTAssertEqual(Data((Recorded.geojs + fill).utf8).count, Decoders.maxBodyBytes)
        XCTAssertNotNil(decode(.geojs, Recorded.geojs + fill))
        XCTAssertNil(decode(.geojs, Recorded.geojs + fill + " "))
        XCTAssertGreaterThan(Decoders.maxBodyBytes, Recorded.freeipapi.utf8.count * 4)
    }

    func testHostileBodiesAreRefusedWithoutHarm() {
        // As deep as the cap allows.
        let depth = Decoders.maxBodyBytes / 2
        let nestedArrays = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
        let nestedObjects = String(repeating: "{\"timezone\":", count: 1000) + "1" + String(repeating: "}", count: 1000)
        let longName = "{\"timezone\":\"America/" + String(repeating: "A", count: 8000) + "\"}"
        for kind in DecoderKind.allCases {
            XCTAssertNil(decode(kind, nestedArrays), "\(kind)")
            XCTAssertNil(decode(kind, nestedObjects), "\(kind)")
            XCTAssertNil(decode(kind, String(repeating: "ip=", count: 4000)), "\(kind)")
            XCTAssertNil(decode(kind, String(repeating: "\n", count: 10_000)), "\(kind)")
            XCTAssertNil(decode(kind, String(repeating: ":", count: 10_000)), "\(kind)")
        }
        // A very long name of the right shape is still only a name; the catalog will not know it.
        XCTAssertEqual(zone(.geojs, longName)?.zone.count, 8008)
    }
}
