import XCTest
@testable import ZCCore

/// Versions, the channel's manifest, the addresses derived from it, what the transport may talk
/// to, and the two maintenance commands of the release workflow (0.4.0).
final class UpdateChannelTests: XCTestCase {
    static let digest = String(repeating: "ab", count: 32)
    static let repository = UpdateRepository("some-owner/some.repo")!

    static func manifestJSON(schema: Any = 1, version: Any = "0.4.1", zip: Any = "ZoneCloak-0.4.1-macos15.zip", sha256: Any = digest,
                             size: Any = 12_345_678, minimumSystem: Any = "15.0", extra: [String: Any] = [:]) -> Data {
        var object: [String: Any] = ["schema": schema, "version": version, "zip": zip, "sha256": sha256, "size": size,
                                     "minimumSystem": minimumSystem]
        for (key, value) in extra { object[key] = value }
        // swiftlint:disable:next force_try
        return try! JSONSerialization.data(withJSONObject: object)
    }

    static func manifest(_ version: String = "0.4.1", digest: String = digest, bytes: Int = 12_345_678, system: String = "15.0") -> UpdateManifest {
        UpdateManifest(version: ReleaseVersion(version)!, zipName: "ZoneCloak-\(version)-macos15.zip", zipSHA256: digest, zipBytes: bytes,
                       minimumSystem: SystemVersion(system)!)!
    }

    // MARK: Versions

    func testOnlyTheExactFormIsAVersion() {
        for text in ["0.4.0", "0.4.1-dev", "10.20.30", "1.0.0-rc.1", "1.0.0-ci-2", "9999.9999.9999", "0.0.0"] {
            XCTAssertEqual(ReleaseVersion(text)?.description, text, text)
        }
        for text in ["", "1", "1.2", "1.2.3.4", "v1.2.3", "V1.2.3", "01.2.3", "1.02.3", "1.2.03", "1.2.3-", "1.2.3+build", "1.2.3-dev+1",
                     " 1.2.3", "1.2.3 ", "1.2.3\n", "1.2.３", "12345.0.0", "1.2.3--x", "1.2.3-a..b", "1.2.3-.a", "1.2.3-a.", "1.2.3-é",
                     "1.2.3-a b", "1.2.3-a/b", "1..3", ".1.2", "1.2.", "-1.2.3", "1.-2.3", "1.2.3-" + String(repeating: "a", count: 25),
                     "0x1.2.3", "1.2.3\u{0}", "1,2,3", "１.2.3", "1.2.3-dev\u{200B}"] {
            XCTAssertNil(ReleaseVersion(text), "\"\(text)\" is no version")
        }
    }

    func testAReleaseHasNoSuffix() {
        XCTAssertEqual(ReleaseVersion("0.4.0")?.isRelease, true)
        XCTAssertEqual(ReleaseVersion("0.4.0-dev")?.isRelease, false)
        XCTAssertEqual(ReleaseVersion("0.4.0-dev")?.core, "0.4.0")
    }

    func testTheOrderIsByTheNumbersAndASuffixIsBelowItsRelease() {
        // Each line: lower, higher.
        let pairs = [("0.3.1", "0.4.0"), ("0.4.0", "0.4.1"), ("0.4.9", "0.5.0"), ("0.9.0", "0.10.0"), ("0.4.9", "0.4.10"),
                     ("0.99.99", "1.0.0"), ("0.4.0-dev", "0.4.0"), ("0.3.9", "0.4.0-dev"), ("0.4.0-ci", "0.4.0-dev"),
                     ("0.4.0-dev", "0.4.1-dev"), ("0.3.2-dev", "0.4.0"), ("2.0.0-rc.1", "2.0.0")]
        for (low, high) in pairs {
            let a = ReleaseVersion(low)!, b = ReleaseVersion(high)!
            XCTAssertTrue(a < b, "\(low) < \(high)")
            XCTAssertFalse(b < a, "\(high) is not below \(low)")
            XCTAssertNotEqual(a, b)
        }
        XCTAssertFalse(ReleaseVersion("0.4.0")! < ReleaseVersion("0.4.0")!)
        XCTAssertEqual(ReleaseVersion("0.4.0"), ReleaseVersion("0.4.0"))
        // A release is never below a suffixed build of the same numbers: no release is replaced by one.
        XCTAssertFalse(ReleaseVersion("0.4.0")! < ReleaseVersion("0.4.0-zzz")!)
    }

    func testASystemVersionHasOneToThreeNumbers() {
        XCTAssertEqual(SystemVersion("15"), SystemVersion("15.0.0"))
        XCTAssertEqual(SystemVersion("15.0"), SystemVersion("15.0.0"))
        XCTAssertTrue(SystemVersion("15.6.1")! < SystemVersion("26.0")!)
        XCTAssertTrue(SystemVersion("26.0")! < SystemVersion("26.0.1")!)
        XCTAssertFalse(SystemVersion("27.3")! < SystemVersion("15.7")!)
        for text in ["", "15.", ".15", "15.0.0.0", "15.a", "015", "macOS 15", "15.0 ", "15,0", "99999"] {
            XCTAssertNil(SystemVersion(text), "\"\(text)\"")
        }
    }

    // MARK: The repository

    func testARepositoryIsTwoPlainNames() {
        XCTAssertEqual(UpdateRepository("owner/name")?.name, "owner/name")
        XCTAssertEqual(UpdateRepository("some-owner/some.repo_2")?.name, "some-owner/some.repo_2")
        for text in [nil, "", "owner", "owner/", "/name", "owner/name/more", "owner/..", "../name", "owner/na me", "owner/name?x=1",
                     "owner/name#x", "owner@evil/name", "owner/na%2fme", "https://github.com/owner/name", "owner\\name", "öwner/name"] {
            XCTAssertNil(UpdateRepository(text), "\(text ?? "nil")")
        }
        // The log never carries where the build came from.
        XCTAssertFalse("\(Self.repository)".contains("some-owner"))
    }

    // MARK: The manifest

    func testAManifestAsCIWritesItIsRead() throws {
        let manifest = try XCTUnwrap(UpdateManifest.parse(Self.manifestJSON()))
        XCTAssertEqual(manifest, Self.manifest())
        XCTAssertEqual(manifest.version, ReleaseVersion("0.4.1"))
        XCTAssertEqual(manifest.zipName, "ZoneCloak-0.4.1-macos15.zip")
        XCTAssertEqual(manifest.bundleName, "ZoneCloak-0.4.1-macos15.zip.sigstore.json")
        XCTAssertEqual(manifest.zipSHA256, Self.digest)
        XCTAssertEqual(manifest.zipBytes, 12_345_678)
        XCTAssertEqual(manifest.minimumSystem, SystemVersion("15.0"))
        // Keys this version does not know are passed over.
        XCTAssertEqual(UpdateManifest.parse(Self.manifestJSON(extra: ["notes": "x", "url": "https://evil.example/a.zip"])), manifest)
    }

    func testAnythingElseIsNoManifest() {
        let bad: [(String, Data)] = [
            ("empty", Data()),
            ("not JSON", Data("stable".utf8)),
            ("an array", Data("[1]".utf8)),
            ("JSON and more", Self.manifestJSON() + Data("{}".utf8)),
            ("schema 2", Self.manifestJSON(schema: 2)),
            ("schema 0", Self.manifestJSON(schema: 0)),
            ("schema as text", Self.manifestJSON(schema: "1")),
            ("no version", Self.manifestJSON(version: NSNull())),
            ("version a number", Self.manifestJSON(version: 4)),
            ("version not of the form", Self.manifestJSON(version: "v0.4.1", zip: "ZoneCloak-v0.4.1-macos15.zip")),
            ("the name states another version", Self.manifestJSON(version: "0.4.1", zip: "ZoneCloak-0.4.2-macos15.zip")),
            ("the name states a suffix the version has not", Self.manifestJSON(version: "0.4.1", zip: "ZoneCloak-0.4.1-dev-macos15.zip")),
            ("name without builder", Self.manifestJSON(zip: "ZoneCloak-0.4.1.zip")),
            ("name with a path", Self.manifestJSON(zip: "../ZoneCloak-0.4.1-macos15.zip")),
            ("name with a folder", Self.manifestJSON(zip: "x/ZoneCloak-0.4.1-macos15.zip")),
            ("builder in upper case", Self.manifestJSON(zip: "ZoneCloak-0.4.1-MacOS15.zip")),
            ("builder too long", Self.manifestJSON(zip: "ZoneCloak-0.4.1-abcdefghijklm.zip")),
            ("builder with a dot", Self.manifestJSON(zip: "ZoneCloak-0.4.1-mac.os.zip")),
            ("another product", Self.manifestJSON(zip: "Zonecloak-0.4.1-macos15.zip")),
            ("another ending", Self.manifestJSON(zip: "ZoneCloak-0.4.1-macos15.zip.exe")),
            ("a query in the name", Self.manifestJSON(zip: "ZoneCloak-0.4.1-macos15.zip?x=.zip")),
            ("digest too short", Self.manifestJSON(sha256: String(repeating: "a", count: 63))),
            ("digest too long", Self.manifestJSON(sha256: String(repeating: "a", count: 65))),
            ("digest in upper case", Self.manifestJSON(sha256: String(repeating: "AB", count: 32))),
            ("digest not hexadecimal", Self.manifestJSON(sha256: String(repeating: "g", count: 64))),
            ("digest with a prefix", Self.manifestJSON(sha256: "sha256:" + String(repeating: "a", count: 57))),
            ("size zero", Self.manifestJSON(size: 0)),
            ("size below zero", Self.manifestJSON(size: -1)),
            ("size beyond the limit", Self.manifestJSON(size: UpdateLimits.zipBytes + 1)),
            ("size as text", Self.manifestJSON(size: "12345678")),
            ("size with a fraction", Self.manifestJSON(size: 1.5)),
            ("no minimum system", Self.manifestJSON(minimumSystem: NSNull())),
            ("minimum system not a version", Self.manifestJSON(minimumSystem: "any")),
        ]
        for (what, data) in bad {
            XCTAssertNil(UpdateManifest.parse(data), what)
        }
        // The largest archive there may be is one.
        XCTAssertNotNil(UpdateManifest.parse(Self.manifestJSON(size: UpdateLimits.zipBytes)))
    }

    func testAManifestBeyondItsSizeIsNotRead() {
        XCTAssertEqual(UpdateLimits.manifestBytes, 16 * 1024)
        XCTAssertEqual(UpdateLimits.bundleBytes, 64 * 1024)
        XCTAssertEqual(UpdateLimits.zipBytes, 64 * 1024 * 1024)
        let padded = Self.manifestJSON(extra: ["padding": String(repeating: "x", count: UpdateLimits.manifestBytes)])
        XCTAssertGreaterThan(padded.count, UpdateLimits.manifestBytes)
        XCTAssertNil(UpdateManifest.parse(padded))
        // Up to the limit it is read: the limit is on the bytes, not on what they say.
        let fits = Self.manifestJSON(extra: ["padding": String(repeating: "x", count: 15_000)])
        XCTAssertLessThanOrEqual(fits.count, UpdateLimits.manifestBytes)
        XCTAssertNotNil(UpdateManifest.parse(fits))
    }

    func testWhatIsWrittenIsReadBackTheSame() throws {
        let manifest = Self.manifest("1.2.3", bytes: 64 * 1024 * 1024, system: "26.1")
        let data = manifest.encoded()
        XCTAssertLessThanOrEqual(data.count, UpdateLimits.manifestBytes)
        XCTAssertEqual(UpdateManifest.parse(data), manifest)
        XCTAssertEqual(manifest.encoded(), data, "the same manifest gives the same bytes")
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.hasSuffix("}\n"))
        XCTAssertFalse(text.contains("http"), "the manifest names no address")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["schema", "version", "zip", "sha256", "size", "minimumSystem"])
        // Kept between runs by the same rules.
        XCTAssertEqual(try JSONDecoder().decode(UpdateManifest.self, from: JSONEncoder().encode(manifest)), manifest)
        XCTAssertThrowsError(try JSONDecoder().decode(UpdateManifest.self, from: Self.manifestJSON(sha256: "abc")))
        XCTAssertFalse("\(manifest)".contains(Self.digest))
    }

    // MARK: Addresses

    func testTheThreeAddressesAreDerivedAndNothingElseIsAsked() {
        let manifest = Self.manifest()
        XCTAssertEqual(UpdateChannel.manifestURL(Self.repository), "https://raw.githubusercontent.com/some-owner/some.repo/updates/stable.json")
        XCTAssertEqual(UpdateChannel.zipURL(Self.repository, manifest),
                       "https://github.com/some-owner/some.repo/releases/download/v0.4.1/ZoneCloak-0.4.1-macos15.zip")
        XCTAssertEqual(UpdateChannel.bundleURL(Self.repository, manifest),
                       "https://github.com/some-owner/some.repo/releases/download/v0.4.1/ZoneCloak-0.4.1-macos15.zip.sigstore.json")
        for url in [UpdateChannel.manifestURL(Self.repository), UpdateChannel.zipURL(Self.repository, manifest),
                    UpdateChannel.bundleURL(Self.repository, manifest)] {
            XCTAssertTrue(UpdateTransportRules.allows(url), url)
        }
    }

    func testOnlyGitHubsFourHostsOverHTTPSAreAllowed() {
        let allowed = [
            "https://github.com/o/n/releases/download/v0.4.1/ZoneCloak-0.4.1-macos15.zip",
            "https://raw.githubusercontent.com/o/n/updates/stable.json",
            "https://objects.githubusercontent.com/github-production-release-asset/1/2?X-Amz-Signature=abc&response-content-disposition=attachment%3B",
            "https://release-assets.githubusercontent.com/github-production-release-asset/1/2?sp=r&sig=a%2Bb",
            "https://github.com/",
        ]
        for url in allowed { XCTAssertTrue(UpdateTransportRules.allows(url), url) }
        let refused = [
            "http://github.com/o/n",
            "HTTPS://github.com/o/n",
            "https://GitHub.com/o/n",
            "https://github.com",
            "https://github.com.evil.example/o/n",
            "https://evil.example/github.com/o/n",
            "https://raw.githubusercontent.com@evil.example/o/n",
            "https://github.com@evil.example/",
            "https://user:pass@github.com/o/n",
            "https://user@github.com/o/n",
            "https://github.com:443/o/n",
            "https://github.com:8443/o/n",
            "https://github.com./o/n",
            "https://api.github.com/repos/o/n",
            "https://codeload.github.com/o/n",
            "https://gist.githubusercontent.com/o/n",
            "https://xgithub.com/o/n",
            "https://githubusercontent.com/o/n",
            "https://140.82.112.3/o/n",
            "https://[2606:50c0:8000::154]/o/n",
            "https://github.com\\@evil.example/",
            "https://github.com%2f@evil.example/",
            "https://github.com/o/n@evil.example",
            "https://github.com/o/n\\..\\x",
            "https://github.com/o/n x",
            "https://github.com/o/n\n",
            "https://github.com/o/n\u{0}",
            "https://github.com/é",
            "https://github.com?x=/",
            "https://github.com#/",
            "https:///github.com/o/n",
            "https:/github.com/o/n",
            "//github.com/o/n",
            "github.com/o/n",
            "file:///etc/passwd",
            "ftp://github.com/o/n",
            " https://github.com/o/n",
            "",
            "https://github.com/" + String(repeating: "a", count: UpdateTransportRules.maxURLBytes),
        ]
        for url in refused { XCTAssertFalse(UpdateTransportRules.allows(url), url.debugDescription) }
    }

    func testThePartsTheSystemsParserFoundMustAgree() {
        func allows(_ scheme: String?, _ host: String?, port: Int? = nil, user: String? = nil, password: String? = nil) -> Bool {
            UpdateTransportRules.allows(scheme: scheme, host: host, port: port, user: user, password: password)
        }
        for host in UpdateTransportRules.hosts { XCTAssertTrue(allows("https", host), host) }
        XCTAssertEqual(UpdateTransportRules.hosts.count, 4)
        XCTAssertFalse(allows("http", "github.com"))
        XCTAssertFalse(allows(nil, "github.com"))
        XCTAssertFalse(allows("https", nil))
        XCTAssertFalse(allows("https", "github.com.evil.example"))
        XCTAssertFalse(allows("https", "evil.example"))
        XCTAssertFalse(allows("https", "GITHUB.COM"))
        XCTAssertFalse(allows("https", "github.com", port: 443))
        XCTAssertFalse(allows("https", "github.com", user: "x"))
        XCTAssertFalse(allows("https", "github.com", password: "x"))
        XCTAssertFalse(allows("https", "140.82.112.3"))
    }

    func testWhatIsSaidAboutTheSenderIsFixed() {
        // No version, no system, no identifier: nothing that tells one Mac from another.
        XCTAssertEqual(UpdateTransportRules.userAgent, "ZoneCloak")
    }

    // MARK: Requests

    func testARequestIsOnlyMadeForAnAllowedAddressAndAFileOfTheForm() {
        let good = "https://github.com/o/n/releases/download/v0.4.1/ZoneCloak-0.4.1-macos15.zip"
        XCTAssertNotNil(UpdateFetchRequest(url: good, cap: 10, destination: .memory))
        XCTAssertNotNil(UpdateFetchRequest(url: good, cap: 10, destination: .file(name: "ZoneCloak-0.4.1-macos15.zip")))
        XCTAssertNotNil(UpdateFetchRequest(url: good, cap: 10, destination: .file(name: "ZoneCloak-0.4.1-macos15.zip.sigstore.json")))
        XCTAssertNil(UpdateFetchRequest(url: "https://evil.example/a.zip", cap: 10, destination: .memory))
        XCTAssertNil(UpdateFetchRequest(url: good, cap: 0, destination: .memory))
        XCTAssertNil(UpdateFetchRequest(url: good, cap: -1, destination: .memory))
        for name in ["", "a.zip", "../ZoneCloak-0.4.1-macos15.zip", "ZoneCloak-0.4.1-macos15.zip.sigstore.json.sigstore.json",
                     ".sigstore.json", "stable.json", "ZoneCloak-0.4.1-macos15.zip/x"] {
            XCTAssertNil(UpdateFetchRequest(url: good, cap: 10, destination: .file(name: name)), name)
        }
        XCTAssertFalse("\(UpdateFetchRequest(url: good, cap: 10, destination: .memory)!)".contains("github"), "no address in a log line")
    }

    func testTheUpdatesFolderIsUnderTheHomeFolder() {
        XCTAssertEqual(UpdatePaths.directory(userHome: "/Users/sample"), "/Users/sample/Library/Application Support/ZoneCloak/updates")
    }

    // MARK: The maintenance commands

    func testTheTwoMaintenanceCommandsAreReadAndNothingElseIs() throws {
        XCTAssertNil(UpdateMaintenanceCommand.parse([]))
        XCTAssertNil(UpdateMaintenanceCommand.parse(["status"]))
        XCTAssertNil(UpdateMaintenanceCommand.parse(["update", "check"]))
        XCTAssertEqual(try XCTUnwrap(UpdateMaintenanceCommand.parse(["verify-update", "/tmp/a.zip", "b.json"])).get(),
                       .verifyUpdate(zipPath: "/tmp/a.zip", bundlePath: "b.json"))
        XCTAssertEqual(try XCTUnwrap(UpdateMaintenanceCommand.parse(["release-manifest", "dist/ZoneCloak-0.4.1-macos15.zip"])).get(),
                       .releaseManifest(zipPath: "dist/ZoneCloak-0.4.1-macos15.zip"))
        for arguments in [["verify-update"], ["verify-update", "a.zip"], ["verify-update", "a.zip", "b", "c"], ["release-manifest"],
                          ["release-manifest", "a", "b"], ["release-manifest", "--json"], ["release-manifest", ""],
                          ["verify-update", "a.zip", "b\n"], ["release-manifest", String(repeating: "a", count: 1025)]] {
            guard case .failure(let error)? = UpdateMaintenanceCommand.parse(arguments) else { return XCTFail("\(arguments)") }
            XCTAssertEqual(error.message, UpdateMaintenanceCommand.usage)
        }
        // Hidden: the usage of the command line does not name them.
        for language in Language.allCases {
            for name in UpdateMaintenanceCommand.names { XCTAssertFalse(CLIArguments.usage(language).contains(name)) }
        }
    }

    func testTheReleaseManifestIsMadeFromTheArchivesNameAndWhatWasMeasured() throws {
        let data = try XCTUnwrap(UpdateMaintenance.releaseManifest(zipPath: "/tmp/dist/ZoneCloak-0.4.1-macos15.zip", zipBytes: 7_000_000,
                                                                   zipSHA256: Self.digest, minimumSystem: "15.0"))
        XCTAssertLessThanOrEqual(data.count, UpdateLimits.manifestBytes)
        XCTAssertEqual(UpdateManifest.parse(data), Self.manifest(bytes: 7_000_000))
        func made(_ path: String = "ZoneCloak-0.4.1-macos15.zip", bytes: Int = 7, digest: String = Self.digest, system: String? = "15.0") -> Data? {
            UpdateMaintenance.releaseManifest(zipPath: path, zipBytes: bytes, zipSHA256: digest, minimumSystem: system)
        }
        XCTAssertNotNil(made())
        XCTAssertNil(made("ZoneCloak-0.4.1-dev-macos15.zip"), "only a release goes into the channel")
        XCTAssertNil(made("payload.zip"))
        XCTAssertNil(made(""))
        XCTAssertNil(made(bytes: 0))
        XCTAssertNil(made(bytes: UpdateLimits.zipBytes + 1))
        XCTAssertNil(made(digest: Self.digest.uppercased()))
        XCTAssertNil(made(system: nil))
        XCTAssertNil(made(system: "fifteen"))
    }

    func testVerifyUpdateSaysYesOnlyToAProvenReleaseOfTheSameVersion() {
        let zip = "/tmp/dist/ZoneCloak-0.4.1-macos15.zip"
        XCTAssertTrue(UpdateMaintenance.verifyUpdate(zipPath: zip, provenance: .proven(subjectName: "ZoneCloak-0.4.1-macos15.zip")))
        // Another builder's archive of the same version: the digest is what bound it.
        XCTAssertTrue(UpdateMaintenance.verifyUpdate(zipPath: zip, provenance: .proven(subjectName: "dist/ZoneCloak-0.4.1-macos26.zip")))
        XCTAssertFalse(UpdateMaintenance.verifyUpdate(zipPath: zip, provenance: .refused))
        XCTAssertFalse(UpdateMaintenance.verifyUpdate(zipPath: zip, provenance: .proven(subjectName: "ZoneCloak-0.4.2-macos15.zip")))
        XCTAssertFalse(UpdateMaintenance.verifyUpdate(zipPath: zip, provenance: .proven(subjectName: "install.sh")))
        XCTAssertFalse(UpdateMaintenance.verifyUpdate(zipPath: "/tmp/payload.zip", provenance: .proven(subjectName: "ZoneCloak-0.4.1-macos15.zip")))
        XCTAssertFalse(UpdateMaintenance.verifyUpdate(zipPath: "ZoneCloak-0.4.1-dev-macos15.zip",
                                                      provenance: .proven(subjectName: "ZoneCloak-0.4.1-dev-macos15.zip")))
    }
}
