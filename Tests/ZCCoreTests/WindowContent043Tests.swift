import XCTest
@testable import ZCCore

/// The kinds of row and the header the 0.4.3 window adds to `WindowContent`: what each puts in
/// the text form, and which controls it gives `debug press` (folded ones included: a control is
/// pressable whether or not its group is open).
final class WindowContent043Tests: XCTestCase {
    private let tap = ActionItem(id: "x.tap", title: "Tap", action: .checkExitNow)

    private func page(_ sections: [WindowSection], banners: [NoteItem] = [], header: StatusHeader? = nil,
                      confirmation: ConfirmationItem? = nil) -> WindowContent {
        WindowContent(page: .overview, navigation: [], heading: "Overview", banners: banners, sections: sections,
                      confirmation: confirmation, header: header)
    }

    /// The lines after the page's heading.
    private func body(_ content: WindowContent) -> [String] { Array(content.render().dropFirst(2)) }

    func testTheHeaderIsATildeLineWithItsSubtitleInfoAndButton() {
        let header = StatusHeader(kind: .attention, title: "Protected · 1 Issue", subtitle: "Background Item Missing",
                                  action: ActionItem(id: "overview.todo.agentjobmissing.restore", title: "Restore", action: .restoreAgentJob,
                                                     style: .prominent),
                                  clock: StatusHeader.Clock(zone: "Asia/Tokyo", city: "Tokyo"), info: "First line\nSecond line")
        let made = page([], header: header)
        XCTAssertEqual(body(made), [
            "", "~ attention: Protected · 1 Issue  @ Tokyo (Asia/Tokyo)", "  Background Item Missing",
            "  (i) First line", "      Second line", "  [Restore]",
        ])
        XCTAssertEqual(made.controls.map(\.id), ["overview.todo.agentjobmissing.restore"])
        XCTAssertEqual(StatusHeader.Kind.allCases.map(\.rawValue), ["protected", "attention", "paused", "off", "connecting", "problem"])
        // The plain header: a title only.
        XCTAssertEqual(body(page([], header: StatusHeader(kind: .off, title: "Protection Is Off"))), ["", "~ off: Protection Is Off"])
    }

    func testADisclosureIsAnArrowLineWithItsRowsIndentedAndItsControlsCounted() {
        let details = DisclosureItem(id: "overview.details", title: "Details", rows: [
            .value(ValueItem(id: "overview.exit.state", label: "State", value: "Verified")),
            .actions(id: "x.buttons", [tap]),
            .disclosure(DisclosureItem(id: "x.inner", title: "More", rows: [.value(ValueItem(id: "x.deep", label: "Deep", value: "1"))])),
        ])
        let made = page([WindowSection(id: "s", title: "Connection", rows: [.disclosure(details)])])
        XCTAssertEqual(body(made), ["", "## Connection", "> Details", "  State: Verified", "  [Tap]", "  > More", "    Deep: 1"])
        XCTAssertEqual(made.controls.map(\.id), ["x.tap"], "closed or not, its buttons can be pressed")
        XCTAssertEqual(made.allRows.map(\.id), ["overview.details", "overview.exit.state", "x.buttons", "x.inner", "x.deep"])
        XCTAssertFalse(details.expanded, "closed until opened")
    }

    func testASummaryRowShowsItsValueAndOpensOnItsRows() {
        let line = CheckLine(id: "overview.fixes.locationServicesOff", mark: .attention, markText: "Not possible here", text: "Location Services off",
                             action: ActionItem(id: "overview.fixes.locationServicesOff.settings", title: "Open", action: .openSettings(.locationServices)))
        let closed = SummaryItem(id: "overview.fixes.summary", label: "Privacy Fixes", value: "5 of 6 applied", rows: [.check(line)])
        var open = closed
        open.expanded = true
        open.action = ActionItem(id: "x.go", title: "Go", action: .go(.check))
        XCTAssertEqual(body(page([WindowSection(id: "overview.fixes", rows: [.summary(closed)])])), [
            "", "Privacy Fixes · 5 of 6 applied ›", "  [Not possible here] Location Services off  [Open]",
        ])
        let made = page([WindowSection(id: "overview.fixes", rows: [.summary(open)])])
        XCTAssertEqual(body(made).dropFirst().first, "Privacy Fixes · 5 of 6 applied ⌄  [Go]")
        XCTAssertEqual(made.controls.map(\.id), ["x.go", "overview.fixes.locationServicesOff.settings"])
        XCTAssertEqual(closed.tone, .neutral)
    }

    func testAListFooterAddsAndRemovesTheSelectedRowWithTheRowsOwnIds() {
        let remove = ActionItem(id: "apps.protected.com.apple.Safari.remove", title: "Remove…", action: .unprotect("com.apple.Safari"))
        let footer = ListFooterItem(id: "apps.footer", add: ActionItem(id: "apps.other", title: "Add…", action: .pickOtherApp),
                                    remove: [ListFooterItem.Removal(rowID: "apps.protected.com.apple.Safari", action: remove)])
        let made = page([WindowSection(id: "apps.protected", rows: [.listFooter(footer)])])
        XCTAssertEqual(body(made), ["", "+ [Add…]", "− apps.protected.com.apple.Safari: [Remove…]"])
        XCTAssertEqual(made.controls.map(\.id), ["apps.other", "apps.protected.com.apple.Safari.remove"])
        XCTAssertEqual(footer.removal(for: "apps.protected.com.apple.Safari")?.id, remove.id)
        XCTAssertNil(footer.removal(for: "apps.protected.org.mozilla.firefox"), "nothing selected: − is disabled")
        XCTAssertEqual(body(page([WindowSection(id: "s", rows: [.listFooter(ListFooterItem(id: "f"))])])), ["", "+ —"])
    }

    func testInfoIsAnIndentedLineUnderWhatItBelongsTo() {
        let rows: [WindowRow] = [
            .note(NoteItem(id: "n", tone: .attention, title: "Turn On TUN Mode", text: "TUN mode is off.", actions: [tap], info: "In the client…",
                           details: DisclosureItem(id: "n.details", title: "Details", rows: [
                               .actions(id: "n.details.buttons", [ActionItem(id: "n.copy", title: "Copy", action: .copy("x"))]),
                           ]))),
            .value(ValueItem(id: "v", label: "Mode", value: "Global", info: "What the client says.")),
            .toggle(ToggleItem(id: "t", title: "Also pause programs it starts", isOn: false, turnOn: .checkExitNow, turnOff: .checkExitNow,
                               info: "Helpers it starts.")),
        ]
        let made = page([WindowSection(id: "s", rows: rows)])
        XCTAssertEqual(body(made), [
            "", "! Turn On TUN Mode", "  TUN mode is off.", "  (i) In the client…", "  [Tap]", "  > Details", "    [Copy]",
            "Mode: Global", "  (i) What the client says.",
            "(off) Also pause programs it starts", "  (i) Helpers it starts.",
        ])
        XCTAssertEqual(made.controls.map(\.id), ["x.tap", "n.copy", "t"])
    }

    func testABannersFoldedNotesAreItsControlsAndAQuestionStillTakesThemAll() {
        let banner = NoteItem(id: "overview.migration", tone: .attention, text: "ZoneCloak 0.3 changed how apps are protected.",
                              details: DisclosureItem(id: "overview.migration.review", title: "Review…", rows: [
                                  .note(NoteItem(id: "overview.migration.0", text: "A note.")),
                                  .actions(id: "overview.migration.buttons",
                                           [ActionItem(id: "overview.migration.dismiss", title: "Done", action: .dismissMigrationNotes)]),
                              ]))
        let header = StatusHeader(kind: .protected, title: "Protected", action: tap)
        let made = page([], banners: [banner], header: header)
        XCTAssertEqual(Array(body(made).prefix(4)), ["! ZoneCloak 0.3 changed how apps are protected.", "  > Review…", "    A note.", "    [Done]"])
        XCTAssertEqual(made.controls.map(\.id), ["overview.migration.dismiss", "x.tap"])
        // While a question is open, only its two answers can be pressed.
        let asking = page([], banners: [banner], header: header,
                          confirmation: ConfirmationItem(title: "Sure?", text: "", confirm: ActionItem(id: "confirm.ok", title: "OK", action: .confirm),
                                                         cancel: ActionItem(id: "confirm.cancel", title: "Cancel", action: .dismissConfirmation)))
        XCTAssertEqual(asking.controls.map(\.id), ["confirm.ok", "confirm.cancel"])
    }

    /// Every control on every page of every sample has an id of its own, folded ones included.
    func testNoTwoControlsShareAnId() {
        for name in WindowSamples.names {
            for page in WindowPage.allCases {
                guard let made = WindowSamples.content(name, page: page, language: .en) else { continue }
                let ids = made.controls.map(\.id)
                XCTAssertEqual(Set(ids).count, ids.count, "\(name) \(page): \(ids)")
            }
        }
    }
}
