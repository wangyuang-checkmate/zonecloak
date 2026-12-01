import XCTest
@testable import ZCCore

final class ZoneCatalogTests: XCTestCase {

    /// The identifiers this system itself offers, as the platform layer builds the catalog.
    private func systemCatalog() -> ZoneCatalog {
        ZoneCatalog(names: TimeZone.knownTimeZoneIdentifiers)
    }

    func testAcceptsOrdinaryIdentifiers() {
        let catalog = systemCatalog()
        for zone in ["Asia/Tokyo", "America/New_York", "Europe/London", "America/Argentina/Buenos_Aires",
                     "America/Port-au-Prince", "Australia/Sydney", "Pacific/Auckland", "Africa/Cairo"] {
            XCTAssertEqual(catalog.validate(zone), zone, zone)
        }
    }

    func testRejectsEverythingThatIsNotRegionSlashCity() {
        let catalog = systemCatalog()
        let bad = ["", "UTC", "GMT", "EST", "PST8PDT", "EST5EDT", "GMT+8", "UTC+8", "Etc/GMT+8", "Etc/UTC",
                   "US/Pacific", "Japan", "PRC", "Asia", "Asia/", "/Asia/Tokyo", ":Asia/Tokyo", "Asia/Tokyo ",
                   " Asia/Tokyo", "Asia/To kyo", "Asia/Tokyo\n", "Asia//Tokyo", "Asia/Tokyo/Extra/Parts",
                   "../etc/passwd", "Asia/../Tokyo", "asia/tokyo", "Asia/Nowhere", "Asia/东京", "Asia/Tokyo;rm",
                   "Asia/1Tokyo", "America/New York"]
        for zone in bad {
            XCTAssertNil(catalog.validate(zone), "should reject: \(zone.debugDescription)")
        }
    }

    func testWellFormedIsSyntaxOnly() {
        XCTAssertTrue(ZoneCatalog.isWellFormed("Asia/Nowhere"))
        XCTAssertFalse(ZoneCatalog.isWellFormed("Etc/GMT+8"))
        XCTAssertFalse(ZoneCatalog.isWellFormed("GMT+8"))
    }

    func testNamesOutsideTheSystemListAreRejectedEvenIfWellFormed() {
        let catalog = ZoneCatalog(names: ["Asia/Tokyo"])
        XCTAssertEqual(catalog.validate("Asia/Tokyo"), "Asia/Tokyo")
        XCTAssertNil(catalog.validate("Asia/Seoul"))
        XCTAssertEqual(catalog.all, ["Asia/Tokyo"])
    }

    func testANameThisSystemOffersIsKept() {
        // macOS offers both spellings of Kyiv, and only the older one of Kolkata (measured on 27.0.1).
        let catalog = ZoneCatalog(names: ["Europe/Kyiv", "Europe/Kiev", "Asia/Calcutta", "Asia/Ho_Chi_Minh", "Asia/Tokyo"])
        XCTAssertEqual(catalog.canonicalize("Europe/Kyiv"), "Europe/Kyiv")
        XCTAssertEqual(catalog.canonicalize("Europe/Kiev"), "Europe/Kiev")
        XCTAssertEqual(catalog.canonicalize("Asia/Tokyo"), "Asia/Tokyo")
        XCTAssertEqual(catalog.canonicalize("Asia/Calcutta"), "Asia/Calcutta")
    }

    func testANameThisSystemDoesNotOfferBecomesTheOneItDoes() {
        let catalog = ZoneCatalog(names: ["Europe/Kyiv", "Europe/Kiev", "Asia/Calcutta", "Asia/Ho_Chi_Minh", "Asia/Tokyo"])
        XCTAssertEqual(catalog.canonicalize("Asia/Kolkata"), "Asia/Calcutta")
        XCTAssertEqual(catalog.canonicalize("Asia/Saigon"), "Asia/Ho_Chi_Minh")
        XCTAssertEqual(catalog.canonicalize("Europe/Zaporozhye"), "Europe/Kyiv", "today's name is tried first")
        XCTAssertNil(catalog.canonicalize("Asia/Seoul"), "a zone this system does not have at all")
        XCTAssertNil(catalog.canonicalize("GMT+8"))
        XCTAssertNil(catalog.canonicalize("Japan"), "legacy names are compared, never used")
    }

    func testTodaysNameIsUsedWhenOnlyItIsOffered() {
        let catalog = ZoneCatalog(names: ["Europe/Kyiv"])
        XCTAssertEqual(catalog.canonicalize("Europe/Kiev"), "Europe/Kyiv")
        let older = ZoneCatalog(names: ["Europe/Kiev"])
        XCTAssertEqual(older.canonicalize("Europe/Kyiv"), "Europe/Kiev")
    }

    func testEquivalenceIsSharingAListOfNames() {
        XCTAssertTrue(ZoneCatalog.equivalent("Europe/Kiev", "Europe/Kyiv"))
        XCTAssertTrue(ZoneCatalog.equivalent("Asia/Calcutta", "Asia/Kolkata"))
        XCTAssertTrue(ZoneCatalog.equivalent("Asia/Kolkata", "Asia/Calcutta"))
        XCTAssertTrue(ZoneCatalog.equivalent("Asia/Tokyo", "Asia/Tokyo"))
        XCTAssertTrue(ZoneCatalog.equivalent("Asia/Saigon", "Asia/Ho_Chi_Minh"))
        XCTAssertTrue(ZoneCatalog.equivalent("US/Eastern", "America/New_York"))
        XCTAssertTrue(ZoneCatalog.equivalent("Japan", "Asia/Tokyo"))
        XCTAssertFalse(ZoneCatalog.equivalent("Asia/Tokyo", "Asia/Seoul"))
        XCTAssertFalse(ZoneCatalog.equivalent("Europe/Kiev", "Europe/Moscow"))
    }

    func testZonesThatOnlyShareTheirClockAreDifferentZones() {
        // The time zone database links these since 2022; a web page still sees two names.
        XCTAssertFalse(ZoneCatalog.equivalent("Europe/Stockholm", "Europe/Berlin"))
        XCTAssertFalse(ZoneCatalog.equivalent("Europe/Oslo", "Europe/Copenhagen"))
        XCTAssertFalse(ZoneCatalog.equivalent("Europe/Amsterdam", "Europe/Brussels"))
        XCTAssertFalse(ZoneCatalog.equivalent("Asia/Kuala_Lumpur", "Asia/Singapore"))
    }

    func testUniversalTimeAndGreenwichMeanTimeAreOneZone() {
        // A system set to UTC is called "GMT" by Foundation and "UTC" by JavaScript engines.
        XCTAssertTrue(ZoneCatalog.equivalent("UTC", "GMT"))
        XCTAssertTrue(ZoneCatalog.equivalent("GMT", "UTC"))
        XCTAssertTrue(ZoneCatalog.equivalent("Etc/UTC", "GMT"))
        XCTAssertTrue(ZoneCatalog.equivalent("Etc/Zulu", "Etc/Greenwich"))
        XCTAssertTrue(ZoneCatalog.equivalent("Universal", "GMT0"))
        // Places that merely have that clock today are not that zone, and neither is an offset.
        XCTAssertFalse(ZoneCatalog.equivalent("GMT", "Europe/London"))
        XCTAssertFalse(ZoneCatalog.equivalent("UTC", "Atlantic/Reykjavik"))
        XCTAssertFalse(ZoneCatalog.equivalent("UTC", "Africa/Abidjan"))
        XCTAssertFalse(ZoneCatalog.equivalent("UTC", "Etc/GMT+1"))
        XCTAssertFalse(ZoneCatalog.equivalent("GMT", "Etc/GMT-8"))
        // Neither can be asked for as a target: only places can.
        let catalog = systemCatalog()
        XCTAssertNil(catalog.canonicalize("UTC"))
        XCTAssertNil(catalog.canonicalize("GMT"))
        XCTAssertNil(catalog.canonicalize("Etc/UTC"))
    }

    func testTheSelfCheckRecognisesARealZoneOfUTCUnderEitherName() {
        XCTAssertEqual(DoctorEvaluator.label("GMT", target: "Asia/Tokyo", real: "UTC"), "real")
        XCTAssertEqual(DoctorEvaluator.label("UTC", target: "Asia/Tokyo", real: "GMT"), "real")
        XCTAssertEqual(DoctorEvaluator.label("Europe/London", target: "Asia/Tokyo", real: "UTC"), "other")
    }

    func testNameTableIsWellFormed() {
        for (name, first) in ZoneLinks.canonical {
            XCTAssertNil(ZoneLinks.canonical[first], "\(first) is the first name of \(name)'s list but has a first name itself")
            XCTAssertNotEqual(name, first)
        }
        for (first, modern) in ZoneLinks.modern {
            XCTAssertEqual(ZoneCatalog.resolve(modern), first, "\(modern) should belong to the list of \(first)")
            XCTAssertTrue(ZoneCatalog.isWellFormed(modern), modern)
        }
        XCTAssertEqual(ZoneLinks.modern["Asia/Calcutta"], "Asia/Kolkata")
        XCTAssertEqual(ZoneLinks.modern["Europe/Kiev"], "Europe/Kyiv")
    }

    func testEveryPlaceNamePointsAtAZoneThisSystemKnows() {
        let catalog = systemCatalog()
        for (place, zone) in ZoneCatalog.places {
            XCTAssertNotNil(catalog.canonicalize(zone), "\(place) -> \(zone)")
        }
    }

    func testSearchRanksExactThenPrefixThenSubstring() {
        let catalog = systemCatalog()
        XCTAssertEqual(catalog.search("tokyo").first?.zone, "Asia/Tokyo")
        XCTAssertEqual(catalog.search("Tokyo").first?.label, "Tokyo")
        XCTAssertEqual(catalog.search("new york").first?.zone, "America/New_York")
        XCTAssertEqual(catalog.search("new_york").first?.zone, "America/New_York")
        // A prefix match comes before a match in the middle of a name.
        let san = catalog.search("san", limit: 50).map(\.label)
        XCTAssertTrue(san.first?.lowercased().hasPrefix("san") ?? false)
        XCTAssertFalse(catalog.search("york").isEmpty)
    }

    func testSearchByChineseAndByCitiesThatAreNotZones() {
        let catalog = systemCatalog()
        XCTAssertEqual(catalog.search("北京").first?.zone, "Asia/Shanghai")
        XCTAssertEqual(catalog.search("东京").first?.zone, "Asia/Tokyo")
        XCTAssertEqual(catalog.search("旧金山").first?.zone, "America/Los_Angeles")
        XCTAssertEqual(catalog.search("San Francisco").first?.zone, "America/Los_Angeles")
        XCTAssertEqual(catalog.search("frankfurt").first?.zone, "Europe/Berlin")
        XCTAssertEqual(catalog.search("纽约").first?.label, "纽约")
        // The hit is whatever this system calls the zone (Asia/Calcutta where Kolkata is not offered).
        let mumbai = catalog.search("孟买").first?.zone
        XCTAssertEqual(mumbai.map(ZoneCatalog.resolve), "Asia/Calcutta")
        XCTAssertNotNil(mumbai.flatMap(catalog.validate))
    }

    /// Where the system lists a zone under an old name, today's name of its city finds it, and
    /// the other way round.
    func testSearchFindsAZoneByEitherNameOfItsCity() {
        let old = ZoneCatalog(names: ["Asia/Calcutta", "Europe/Kiev", "Asia/Katmandu", "Asia/Rangoon", "Asia/Saigon", "Asia/Tokyo"])
        XCTAssertEqual(old.search("Kolkata").map(\.zone), ["Asia/Calcutta"])
        XCTAssertEqual(old.search("Kyiv").map(\.zone), ["Europe/Kiev"])
        XCTAssertEqual(old.search("Kathmandu").map(\.zone), ["Asia/Katmandu"])
        XCTAssertEqual(old.search("Yangon").map(\.zone), ["Asia/Rangoon"])
        XCTAssertEqual(old.search("Calcutta").map(\.zone), ["Asia/Calcutta"], "its own name still finds it")
        let new = ZoneCatalog(names: ["Asia/Kolkata", "Europe/Kyiv", "Asia/Tokyo"])
        XCTAssertEqual(new.search("Calcutta").map(\.zone), ["Asia/Kolkata"])
        XCTAssertEqual(new.search("Kiev").map(\.zone), ["Europe/Kyiv"])
        // A zone is listed once, under the name that matches best.
        XCTAssertEqual(new.search("k").filter { $0.zone == "Asia/Kolkata" }.count, 1)
    }

    func testSearchFoldsDiacriticsAndWidth() {
        let catalog = systemCatalog()
        XCTAssertEqual(catalog.search("são paulo").first?.zone, "America/Sao_Paulo")
        XCTAssertEqual(catalog.search("ＴＯＫＹＯ").first?.zone, "Asia/Tokyo")
    }

    func testSearchLimitsAndEmptyQueries() {
        let catalog = systemCatalog()
        XCTAssertEqual(catalog.search("a", limit: 5).count, 5)
        XCTAssertTrue(catalog.search("").isEmpty)
        XCTAssertTrue(catalog.search("   ").isEmpty)
        XCTAssertTrue(catalog.search("zzzzqqq").isEmpty)
        XCTAssertTrue(catalog.search("tokyo", limit: 0).isEmpty)
    }

    func testEachZoneAppearsOnceInResults() {
        let catalog = systemCatalog()
        let zones = catalog.search("s", limit: 500).map(\.zone)
        XCTAssertEqual(zones.count, Set(zones).count)
    }

    func testOffsetLabels() {
        XCTAssertEqual(ZoneCatalog.offsetLabel(seconds: 0), "UTC")
        XCTAssertEqual(ZoneCatalog.offsetLabel(seconds: 32400), "UTC+9")
        XCTAssertEqual(ZoneCatalog.offsetLabel(seconds: 19800), "UTC+5:30")
        XCTAssertEqual(ZoneCatalog.offsetLabel(seconds: 20700), "UTC+5:45")
        XCTAssertEqual(ZoneCatalog.offsetLabel(seconds: -28800), "UTC-8")
        XCTAssertEqual(ZoneCatalog.offsetLabel(seconds: -12600), "UTC-3:30")
        XCTAssertEqual(ZoneCatalog.offsetLabel(seconds: 300), "UTC+0:05")
    }
}
