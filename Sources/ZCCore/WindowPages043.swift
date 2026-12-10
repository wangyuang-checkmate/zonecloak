import Foundation

// The Apps, Time Zone, Privacy Check and Settings pages (0.4.3, the System Settings-style
// redesign). Each page is grouped sections of one-line rows; what is longer than a line is behind
// an ⓘ, a disclosure or a sheet, and every control keeps its identifier (`debug press` and CI use
// them, r6-6 §6).
//
// - Apps: the protected apps, one row each, with no switch: being on the list is the protection.
//   The row says how the app stands (paused, running, not open), and on a second line what wants
//   doing ("Still on the old time zone", with Restart). Its one setting, the helper processes, is
//   behind the row's ⓘ. "+ / −" under the list adds (the Add Apps sheet) and removes.
// - Time Zone: the zone in force and how it is set, then the cities to set it by hand.
// - Privacy Check: the leak test and the helper's diagnostics, each a summary with its buttons,
//   what wants a look one line each, what passed folded into one row; what ZoneCloak can't hide,
//   folded at the bottom.
// - Settings: protection, region format, software update, about, and uninstall and quit.

extension Page {
    // MARK: Apps

    /// Ticks for the apps offered for protection.
    private func pickToggle(_ base: String, _ bundleID: BundleID, _ path: String, ticked: Set<String>, enabled: Bool) -> ToggleItem {
        ToggleItem(id: base + ".pick", title: t(.appsPickToggle), isOn: ticked.contains(bundleID.lowercased()), enabled: enabled,
                   turnOn: .pick(bundleID, path: path, true), turnOff: .pick(bundleID, path: path, false), placement: .checkbox)
    }

    /// The suggested apps (browsers, chat and AI apps installed here), ticked until unticked, with
    /// the line that says so first. Empty once anything is protected.
    private func suggestedApps(ticked: Set<String>, enabled: Bool) -> [WindowRow] {
        let suggestions = WindowModel.suggestions(input)
        guard !suggestions.isEmpty else { return [] }
        var rows: [WindowRow] = [.note(NoteItem(id: "apps.suggest.about", text: t(.appsSuggestAbout)))]
        for app in suggestions {
            guard let bundleID = app.bundleID else { continue }
            let kind: StringKey
            switch AppCatalog.suggestedKind(bundleID) {
            case .browser?: kind = .appsSuggestBrowser
            case .chat?: kind = .appsSuggestChat
            case .assistant?, nil: kind = .appsSuggestAssistant
            }
            let base = "apps.suggest.\(bundleID)"
            rows.append(.app(AppItem(id: base, bundleID: bundleID, name: app.name, path: app.path, status: t(kind), tone: .neutral,
                                     toggles: [pickToggle(base, bundleID, app.path, ticked: ticked, enabled: enabled)])))
        }
        return rows
    }

    /// The Overview of a fresh install: the suggestions, ticked already, and the button that
    /// protects what is ticked.
    func suggestionRows() -> [WindowRow] {
        let count = input.protectedApps.count
        let canAdd = canAsk && count < HelperChannel.maxProtectedApps
        let selection = WindowModel.selection(input, ui: ui)
        let room = count + selection.count <= HelperChannel.maxProtectedApps
        var rows = suggestedApps(ticked: Set(selection.map { $0.bundleID.lowercased() }), enabled: canAdd)
        guard !rows.isEmpty else { return [] }
        if !room {
            rows.append(.note(NoteItem(id: "apps.suggest.full", tone: .attention,
                                       text: t(.appsPickTooMany, ["count": String(HelperChannel.maxProtectedApps)]))))
        }
        rows.append(.actions(id: "apps.suggest.buttons", [
            ActionItem(id: "apps.suggest.protect", title: Strings.count(.btnProtectApps_one, .btnProtectApps_other, selection.count, language),
                       action: .protectPicked, style: .prominent, enabled: canAdd && !selection.isEmpty && room),
        ]))
        return rows
    }

    /// The protected apps by name, numbers by their value ("App 2" before "App 10").
    private var protectedByName: [ProtectedApp] {
        input.protectedApps.sorted { a, b in
            let order = ZoneCatalog.fold(name(a.bundleID)).compare(ZoneCatalog.fold(name(b.bundleID)), options: .numeric)
            return order == .orderedSame ? a.bundleID < b.bundleID : order == .orderedAscending
        }
    }

    /// How an app on the list stands, in a word: paused with the others, running, or not open.
    private func appState(_ app: BundleID) -> String {
        if headline.appsStopped { return t(.appsStatePaused) }
        let running = input.installed.contains { $0.bundleID?.lowercased() == app.lowercased() && $0.isRunning }
        return t(running ? .wRunning : .appsStateNotRunning)
    }

    func apps() -> [WindowSection] {
        let protected = protectedByName
        var restart: Set<String> = []
        for case .restartApps(let apps) in input.protection.whatToDo { restart.formUnion(apps.map { $0.lowercased() }) }
        let stopped = headline.appsStopped
        let full = protected.count >= HelperChannel.maxProtectedApps
        let canAdd = canAsk && !full
        let openSheet = ActionItem(id: "apps.add.show", title: t(.wAddApps), action: .showSheet("apps.add"), enabled: canAdd)

        var rows: [WindowRow] = []
        if notInstalled {
            rows.append(.note(notInstalledNote(id: "apps.unavailable")))
        } else if input.helper == nil {
            rows.append(.note(NoteItem(id: "apps.unavailable", tone: .attention, text: t(.appsNotYet))))
        } else if !input.helperAnswers {
            rows.append(.note(NoteItem(id: "apps.unavailable", tone: .attention, text: t(.appsUnavailable))))
        }
        if let note = daemonAppsUnverified(id: "apps.split") { rows.append(.note(note)) }
        var removals: [ListFooterItem.Removal] = []
        for app in protected {
            let base = "apps.protected.\(app.bundleID)"
            let restarting = restart.contains(app.bundleID.lowercased())
            var actions: [ActionItem] = []
            if restarting {
                // A paused app cannot answer a request to quit. Beside the second line, quiet.
                actions.append(ActionItem(id: base + ".restart", title: t(.btnRestartApps), action: .restartApps([app.bundleID]),
                                          style: .borderless, enabled: !stopped))
            }
            // "−" under the list (and the row's context menu) removes it: the footer carries it.
            removals.append(ListFooterItem.Removal(rowID: base, action: ActionItem(id: base + ".remove", title: t(.btnRemoveApp),
                                                                                    action: .unprotect(app.bundleID), enabled: canAsk)))
            let children = ToggleItem(id: base + ".children", title: t(.appsFreezeChildren), isOn: app.includeForeignChildren, enabled: canAsk,
                                      turnOn: .setFreezeChildren(app.bundleID, true), turnOff: .setFreezeChildren(app.bundleID, false),
                                      placement: .info)
            // Left out of the VPN's tunnel (split tunnelling) goes before "restart it".
            let excluded = daemonAppStatus(app.bundleID)
            rows.append(.app(AppItem(id: base, bundleID: app.bundleID, name: name(app.bundleID), path: app.bundlePath,
                                     status: appState(app.bundleID), tone: excluded != nil || restarting ? .attention : .neutral,
                                     detail: excluded ?? (restarting ? t(.appsRestartStatus) : nil),
                                     toggles: [children], actions: actions, info: t(.appsChildrenInfo) + "\n\n" + t(.appsLocalNetworkInfo) + "\n\n" + t(.appsBonjourInfo),
                                     marker: app.includeForeignChildren ? t(.appsChildrenMarker) : nil)))
        }
        if !protected.isEmpty {
            rows.append(.listFooter(ListFooterItem(id: "apps.protected.footer", add: openSheet, remove: removals)))
        } else if input.helper != nil && !notInstalled {
            // Nothing on the list: what the page is for, and the way to add apps.
            var add = openSheet
            add.style = .prominent
            rows.append(.note(NoteItem(id: "apps.none", title: t(.hlNothingTitle), text: t(.hlNothingText), actions: [add])))
        }
        return [
            WindowSection(id: "apps.protected", title: t(.appsProtectedTitle), rows: rows,
                          footnote: protected.isEmpty ? nil : t(.appsRemoveFootnote)),
            addAppsSheet(protected: protected, full: full, canAdd: canAdd),
        ]
    }

    /// The Add Apps sheet: the suggestions ticked first, then the installed apps to tick (searched
    /// by name), another app picked from disk, and one button that adds everything ticked in one
    /// request. Always on the page, so that its controls can be pressed (`apps.other` is refused,
    /// disabled, without the helper).
    private func addAppsSheet(protected: [ProtectedApp], full: Bool, canAdd: Bool) -> WindowSection {
        let listed = Set(protected.map { $0.bundleID.lowercased() })
        let offered = AppCatalog.catalogue(input.installed, rules: Set(protected.map(\.bundleID))).filter { app in
            guard let bundleID = app.bundleID else { return false }
            return !listed.contains(bundleID.lowercased()) && WindowModel.protectable(bundleID: bundleID, path: app.path, userHome: input.userHome)
        }
        let selection = WindowModel.selection(input, ui: ui)
        let ticked = Set(selection.map { $0.bundleID.lowercased() })
        let room = protected.count + selection.count <= HelperChannel.maxProtectedApps

        var rows: [WindowRow] = []
        if full {
            rows.append(.note(NoteItem(id: "apps.full", tone: .attention, text: t(.appsFull, ["count": String(HelperChannel.maxProtectedApps)]))))
        }
        let suggested = suggestedApps(ticked: ticked, enabled: canAdd)
        rows += suggested
        let suggestedIDs = Set(WindowModel.suggestions(input).compactMap { $0.bundleID?.lowercased() })

        // What is ticked stays in sight, whatever is typed; a suggestion is listed above only.
        let others = offered.filter { !suggestedIDs.contains($0.bundleID?.lowercased() ?? "") }
        let matching = AppCatalog.filter(others, query: ui.appQuery)
        let pickedFirst = others.filter { ticked.contains($0.bundleID?.lowercased() ?? "") }
        let unticked = matching.filter { !ticked.contains($0.bundleID?.lowercased() ?? "") }
        rows.append(.search(SearchItem(id: "apps.search", field: .app, placeholder: t(.wAppSearch), text: ui.appQuery)))
        for app in pickedFirst + unticked.prefix(WindowModel.candidateLimit) {
            guard let bundleID = app.bundleID else { continue }
            let base = "apps.add.\(bundleID)"
            rows.append(.app(AppItem(id: base, bundleID: bundleID, name: app.name, path: app.path, status: app.isRunning ? t(.wRunning) : "",
                                     tone: .neutral, toggles: [pickToggle(base, bundleID, app.path, ticked: ticked, enabled: canAdd)])))
        }
        if matching.isEmpty, !ui.appQuery.trimmingCharacters(in: .whitespaces).isEmpty {
            rows.append(.note(NoteItem(id: "apps.add.none", text: t(.wNoAppMatch))))
        } else if unticked.count > WindowModel.candidateLimit {
            rows.append(.note(NoteItem(id: "apps.add.more", text: t(.wMoreApps, ["count": String(unticked.count - WindowModel.candidateLimit)]))))
        }
        if !selection.isEmpty, !room {
            rows.append(.note(NoteItem(id: "apps.add.toomany", tone: .attention,
                                       text: t(.appsPickTooMany, ["count": String(HelperChannel.maxProtectedApps)]))))
        }
        rows.append(.actions(id: "apps.add.buttons", [
            ActionItem(id: "apps.other", title: t(.wOtherApp), action: .pickOtherApp, enabled: canAdd),
            ActionItem(id: "apps.add.cancel", title: t(.actionCancel), action: .showSheet(nil)),
            ActionItem(id: "apps.add.picked", title: selection.isEmpty ? t(.btnAddOne)
                           : Strings.count(.btnAddApps_one, .btnAddApps_other, selection.count, language),
                       action: .protectPicked, style: .prominent, enabled: canAdd && room && !selection.isEmpty),
        ]))
        return WindowSection(id: "apps.add", title: t(.wAddSection), rows: rows, footnote: t(.appsFootnote3), sheet: true)
    }

    // MARK: Time Zone

    /// "Asia/Tokyo · GMT+9"; a zone that is its own offset ("UTC") is written once.
    func zoneIDLine(_ zone: ZoneID) -> String {
        let label = gmt(zone)
        return label.isEmpty || label == zone || offset(zone) == zone ? zone : "\(zone) · \(label)"
    }

    func zone() -> [WindowSection] {
        let helper = input.helper
        let accepted = helper?.acceptedZone
        var current: [WindowRow] = []
        if notInstalled {
            current.append(.note(notInstalledNote(id: "zone.unavailable")))
        } else if helper == nil {
            current.append(.note(NoteItem(id: "zone.unavailable", tone: .attention, text: t(.zoneUnknown))))
        } else if !input.helperAnswers {
            current.append(.note(NoteItem(id: "zone.unavailable", tone: .attention, text: t(.zoneUnavailable))))
        }
        if let helper = helper {
            // The city, and the zone's identifier and offset under it. No time here: the Overview's
            // header has the clock.
            current.append(.value(ValueItem(id: "zone.accepted", label: t(.zoneAcceptedLabel),
                                            value: accepted.map { ZoneCatalog.label(for: $0, language: language) } ?? t(.zoneNoneYet),
                                            zone: accepted, detail: accepted.map(zoneIDLine))))
            let follow = ActionItem(id: "zone.follow", title: t(.btnFollowAgain), action: .followExit, enabled: canAsk)
            switch helper.following {
            case .following:
                current.append(.value(ValueItem(id: "zone.how", label: t(.zoneHowLabel), value: t(.zoneFollowing))))
            case .manual:
                // Back to following: the quick way, beside the mode.
                current.append(.value(ValueItem(id: "zone.how", label: t(.zoneHowLabel), value: t(.zoneManual), action: follow)))
            case .stopped:
                // Since 0.4.0 the helper follows again by itself; the button is the quick way.
                current.append(.value(ValueItem(id: "zone.how", label: t(.zoneHowLabel), value: t(.zoneStopped))))
                current.append(.note(NoteItem(id: "zone.resumes", text: t(.zoneResumesBySelf), actions: [follow])))
            }
        }
        var sections = [WindowSection(id: "zone.current", title: t(.wCurrent), rows: current)]

        let manual = helper?.following == .manual ? accepted : nil
        func item(_ zone: ZoneID, _ label: String) -> WindowRow {
            let selected = manual.map { ZoneCatalog.equivalent($0, zone) } ?? false
            return .zone(ZoneItem(id: "zone.pick.\(WindowModel.zoneKey(zone))", title: label, detail: zoneIDLine(zone),
                                  selected: selected, enabled: canAsk, action: .setManualZone(zone), zone: zone))
        }
        var rows: [WindowRow] = [.search(SearchItem(id: "zone.search", field: .zone, placeholder: t(.wZoneSearch), text: ui.zoneQuery))]
        let query = ui.zoneQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            rows.append(contentsOf: input.zones.common.map { item($0, ZoneCatalog.label(for: $0, language: language)) })
        } else {
            var matches = input.zones.search(query, limit: WindowModel.zoneLimit)
            // A zone typed out in full is a hit, whatever the place table knows.
            if matches.isEmpty, let exact = input.zones.canonicalize(query) {
                matches = [ZoneMatch(zone: exact, label: ZoneCatalog.label(for: exact, language: language))]
            }
            if matches.isEmpty {
                rows.append(.note(NoteItem(id: "zone.none", text: t(.wNoZoneMatch, ["query": query]))))
            }
            rows.append(contentsOf: matches.map { item($0.zone, $0.label) })
        }
        sections.append(WindowSection(id: "zone.manual", title: t(.zoneManualTitle), rows: rows, footnote: t(.zoneFootnote)))
        return sections
    }

    // MARK: Privacy Check

    func check() -> [WindowSection] {
        // The leak test needs no helper. A copy that is not installed has no helper to ask, and
        // changed nothing on this Mac that could not be hidden.
        if notInstalled {
            return environmentSections() + [WindowSection(id: "check.selftest", title: t(.stTitle),
                                                          rows: [.note(notInstalledNote(id: "check.selftest.unavailable"))])]
        }
        return environmentSections() + [selfTest()] + [daemonDiagnosticsSection()].compactMap { $0 } + [cannotHide()]
            + [savedWiFiSection()].compactMap { $0 }
    }

    /// "Last run 2 hours ago"; `nil` without a time.
    private func lastRun(_ at: Timestamp?) -> String? {
        guard let at = at, at.isFinite, input.now.isFinite, at <= input.now else { return nil }
        return t(.checkLastRun, ["when": UpdateText.ago(at, now: input.now, language: language)])
    }

    /// "2 issues, 1 warning" / "发现 2 项问题，1 项需留意"; "No issues found" for none.
    private func found(issues: Int, warnings: Int, none: StringKey) -> String {
        var parts: [String] = []
        if issues > 0 { parts.append(Strings.count(.checkIssues_one, .checkIssues_other, issues, language)) }
        if warnings > 0 { parts.append(Strings.count(.checkWarnings_one, .checkWarnings_other, warnings, language)) }
        guard !parts.isEmpty else { return t(none) }
        return t(.checkFound, ["list": parts.joined(separator: language == .zhHans ? "，" : ", ")])
    }

    /// What passed, folded into one row: "9 checks passed ›".
    private func passedRow(_ id: String, _ lines: [CheckLine]) -> WindowRow? {
        guard !lines.isEmpty else { return nil }
        return .summary(SummaryItem(id: id, label: Strings.count(.checksPassed_one, .checksPassed_other, lines.count, language), value: "",
                                    tone: .good, rows: lines.map { .check($0) }))
    }

    /// The text of a line of the report as the window splits it: "IPv6: IPv6 traffic … " is the
    /// subject ("IPv6"), which the short title stands for, and the rest, which explains it.
    private func explanation(_ text: String) -> String? {
        let separator = text.range(of: ": ") ?? text.range(of: "：")
        var rest = separator.map { String(text[$0.upperBound...]) } ?? text
        rest = rest.trimmingCharacters(in: .whitespaces)
        // "on. Apps you have allowed …": the state is the title's; the reason after it stays.
        if let stop = rest.range(of: ". ") ?? rest.range(of: "。"), rest.distance(from: rest.startIndex, to: stop.lowerBound) <= 3 {
            rest = String(rest[stop.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        if let first = rest.first, first.isLowercase { rest = first.uppercased() + rest.dropFirst() }
        // "Off." says nothing the title does not.
        return rest.count < 6 ? nil : rest
    }

    /// The leak test (the environment check of 0.2.1): conclusions only, worked out here from the
    /// facts in memory, against the zone the helper set, so that they come in the window's language.
    func environmentSections() -> [WindowSection] {
        let running = input.environment == .running
        let run = ActionItem(id: "check.env.run", title: t(.wEnvRun), action: .runEnvironmentCheck, style: .prominent, enabled: !running)
        var rows: [WindowRow] = []
        /// What points at where the Mac really is (0.4.4), in a group of its own after the rest.
        var place: [WindowRow] = []
        switch input.environment {
        case .never:
            // Before the first run: what the check is for, and the button.
            rows.append(.note(NoteItem(id: "check.env.empty", text: t(.wEnvAbout), actions: [run])))
        case .running:
            rows.append(.note(NoteItem(id: "check.env.summary", tone: .busy, text: t(.wEnvRunning), actions: [run])))
        case .failed(let reason):
            rows.append(.note(NoteItem(id: "check.env.summary", tone: .problem, text: t(.wEnvUnavailable, ["reason": reason]), actions: [run])))
        case .finished(let facts):
            let lines = daemonEnvironment(EnvironmentCheck.assess(facts, target: WindowModel.environmentTarget(input),
                                                                  exitCountry: input.exitCountry,
                                                                  regionFix: input.fixes[.deviceRegionFollowsExit], language: language))
            let problems = lines.filter { $0.verdict == .problem }
            let attention = lines.filter { $0.verdict == .attention }
            let copy = ActionItem(id: "check.env.copy", title: t(.wCopyReport), action: .copyEnvironmentReport, style: .borderless)
            let summary = found(issues: problems.count, warnings: attention.count, none: .wEnvNothingFound)
            let when = lastRun(input.environmentAt)
            rows.append(.note(NoteItem(id: "check.env.summary", tone: problems.isEmpty ? (attention.isEmpty ? .good : .attention) : .problem,
                                       title: when == nil ? nil : summary, text: when ?? summary, actions: [copy, run])))
            func checkLine(_ line: EnvironmentLine) -> CheckLine {
                let mark: CheckLine.Mark
                switch line.verdict {
                case .good: mark = .pass
                case .info: mark = .info
                case .attention: mark = .attention
                case .problem: mark = .fail
                }
                let region = regionLeakAction(line)
                // 0.4.6: Chrome's remembered country, reset from its line (`chromeCountryLeakAction`).
                let chrome = chromeCountryLeakAction(line)
                let detail = [explanation(line.text), line.advice, region.steps, chrome.note].compactMap { $0 }.joined(separator: "\n")
                var action: ActionItem? = region.action ?? savedWiFiLeakAction(line) ?? chrome.action
                if line.id == "location" && line.verdict != .good {
                    action = ActionItem(id: "check.env.location.settings", title: t(.btnOpenLocation), action: .openSettings(.locationServices))
                }
                return CheckLine(id: "check.env.\(line.id)", mark: mark, markText: EnvironmentCheck.word(line.verdict, language),
                                 text: line.title ?? line.text, detail: detail.isEmpty ? nil : detail, action: action, expandable: true)
            }
            // What wants a look first, one line each; what is only worth knowing next; what passed,
            // folded. The lines of where the Mac really is the same way, in their group; the
            // summary above counts them all.
            func group(_ lines: [EnvironmentLine], passedID: String) -> [WindowRow] {
                var shown: [WindowRow] = []
                for verdict in [EnvironmentVerdict.problem, .attention, .info] {
                    shown += lines.filter { $0.verdict == verdict }.map { .check(checkLine($0)) }
                }
                if let passed = passedRow(passedID, lines.filter { $0.verdict == .good }.map(checkLine)) { shown.append(passed) }
                return shown
            }
            let isPlace = { (line: EnvironmentLine) in EnvironmentCheck.placeIDs.contains(line.id) }
            rows += group(lines.filter { !isPlace($0) }, passedID: "check.env.passed")
            place = group(lines.filter(isPlace), passedID: "check.env.place.passed")
        }
        var sections = [WindowSection(id: "check.env", title: t(.wEnvSection), rows: rows, footnote: t(.checkCaption))]
        if !place.isEmpty { sections.append(WindowSection(id: "check.env.place", title: t(.wEnvPlaceSection), rows: place)) }
        return sections
    }

    static func selfTestKeys(_ check: SelfTestCheck) -> (title: StringKey, detail: StringKey) {
        switch check {
        case .systemIntegrity: return (.stSIP, .sdSIP)
        case .zoneList: return (.stZoneList, .sdZoneList)
        case .resolver: return (.stResolver, .sdResolver)
        case .preboot: return (.stPreboot, .sdPreboot)
        case .locationServices: return (.stLocation, .sdLocation)
        case .automaticZone: return (.stAutoZone, .sdAutoZone)
        case .agentSigning: return (.stSigning, .sdSigning)
        }
    }

    /// The helper's diagnostics (its read-only self-test), in the same pattern as the leak test.
    func selfTest() -> WindowSection {
        let running = input.selfTest == .running
        let run = ActionItem(id: "check.run", title: t(.stRun), action: .runSelfTest, style: .normal, enabled: !running && input.helperAnswers)
        var rows: [WindowRow] = []
        switch input.selfTest {
        case .never:
            rows.append(.note(NoteItem(id: "check.selftest.about", text: t(.stAbout), actions: [run])))
        case .running:
            rows.append(.note(NoteItem(id: "check.selftest.summary", tone: .busy, text: t(.stRunning), actions: [run])))
        case .failed:
            rows.append(.note(NoteItem(id: "check.selftest.summary", tone: .problem, text: t(.stFailed), actions: [run])))
        case .finished(let report):
            var lines: [(verdict: SelfTestVerdict, line: CheckLine)] = []
            for check in SelfTestCheck.allCases {
                guard let verdict = report.results[check] else { continue }
                let keys = Page.selfTestKeys(check)
                let mark: CheckLine.Mark
                let word: StringKey
                switch verdict {
                case .pass: (mark, word) = (.pass, .svPass)
                case .attention: (mark, word) = (.attention, .svAttention)
                case .fail: (mark, word) = (.fail, .svFail)
                case .unknown: (mark, word) = (.unknown, .svUnknown)
                }
                lines.append((verdict, CheckLine(id: "check.selftest.\(check.rawValue)", mark: mark, markText: t(word), text: t(keys.title),
                                                 detail: verdict == .pass ? nil : t(keys.detail), expandable: true)))
            }
            let fails = lines.filter { $0.verdict == .fail }.count
            let looks = lines.filter { $0.verdict == .attention || $0.verdict == .unknown }.count
            let summary = found(issues: fails, warnings: looks, none: .stPassed)
            let when = lastRun(input.selfTestAt)
            rows.append(.note(NoteItem(id: "check.selftest.summary", tone: report.passed ? .good : (fails > 0 ? .problem : .attention),
                                       title: when == nil ? nil : summary, text: when ?? summary, actions: [run])))
            let order: [SelfTestVerdict] = [.fail, .attention, .unknown]
            for verdict in order { rows += lines.filter { $0.verdict == verdict }.map { .check($0.line) } }
            if let passed = passedRow("check.selftest.passed", lines.filter { $0.verdict == .pass }.map(\.line)) { rows.append(passed) }
        }
        return WindowSection(id: "check.selftest", title: t(.stTitle), rows: rows)
    }

    static func cannotHideKey(_ item: CannotHide) -> StringKey {
        switch item {
        case .helperVisible: return .chHelperVisible
        case .linkChangeTime: return .chLinkChangeTime
        case .prebootStale: return .chPrebootStale
        case .unifiedLogOffsets: return .chUnifiedLog
        case .cityKeysReturned: return .chCityKeysReturned
        case .locationServicesStillOn: return .chLocationStillOn
        case .webContentNotFrozen: return .chWebContent
        }
    }

    /// What ZoneCloak can't hide, folded at the bottom of the page: one row with how many.
    func cannotHide() -> WindowSection {
        var lines: [WindowRow] = []
        for item in input.protection.cannotHide {
            let id = "check.cannothide.\(item.rawValue)"
            var action: ActionItem?
            if item == .locationServicesStillOn {
                action = ActionItem(id: id + ".settings", title: t(.btnOpenLocation), action: .openSettings(.locationServices))
            }
            lines.append(.check(CheckLine(id: id, mark: .info, markText: t(.chWord), text: t(Page.cannotHideKey(item)), action: action)))
        }
        // While the system DNS fix is in effect, the network still learns one thing at connect
        // time (0.4.4): the window's own line, not the helper's (`CannotHide` is unchanged).
        if input.fixes[.systemDNSFollowsVPN] == .applied {
            lines.append(.check(CheckLine(id: "check.cannothide.dhcpPacket", mark: .info, markText: t(.chWord), text: t(.chDHCPPacket))))
        }
        // 0.4.6: what no fix covers on any Mac (spec §3): the captive probe (not carried out: the
        // spike could not show that turning it off works), the Wi‑Fi country (only Wi‑Fi off hides
        // it), and what the system's own settings tell. The window's lines, not the helper's.
        for (item, key) in [("captiveProbe", StringKey.chCaptiveProbe), ("wifiCountry", .chWiFiCountry), ("systemTraits", .chSystemTraits)] {
            lines.append(.check(CheckLine(id: "check.cannothide." + item, mark: .info, markText: t(.chWord), text: t(key))))
        }
        let count = Strings.count(.chCount_one, .chCount_other, lines.count, language)
        return WindowSection(id: "check.cannothide", rows: [
            .summary(SummaryItem(id: "check.cannothide.summary", label: t(.chTitle), value: count, rows: lines)),
        ])
    }

    // MARK: Settings

    func settings() -> [WindowSection] {
        // About ZoneCloak (0.4.2) beside the version, and the releases page. No way to the
        // downloads while an update was refused as not the published build (`updateSection`).
        var aboutButtons = [ActionItem(id: "settings.about.show", title: t(.abMenuItem), action: .showAbout, style: .borderless)]
        if !updateRefusedOnProvenance, let address = WindowModel.releasesAddress(repository: input.repository) {
            aboutButtons.append(ActionItem(id: "settings.releases", title: t(.wOpenReleases), action: .openURL(address), style: .borderless))
        }
        let about: [WindowRow] = [
            .value(ValueItem(id: "settings.version", label: t(.wVersion), value: input.version)),
            .actions(id: "settings.about.buttons", aboutButtons),
        ]
        let quit = ActionItem(id: "settings.quit", title: t(.btnQuitEllipsis), action: .quit)
        // How ZoneCloak looks (0.4.4): the app's own, so also in a copy that is not installed.
        let appearances: [(appearance: AppearanceChoice, title: StringKey)] = [
            (.system, .appearanceSystem), (.light, .appearanceLight), (.dark, .appearanceDark),
        ]
        let look = WindowSection(id: "settings.display", rows: [
            .choice(ChoiceItem(id: "settings.appearance", title: t(.appearanceTitle), options: appearances.map { item in
                ChoiceOption(id: "settings.appearance.\(item.appearance.rawValue)", title: t(item.title), action: .setAppearance(item.appearance))
            }, selected: "settings.appearance.\(input.appearance.rawValue)")),
        ])
        // Not installed: no switch (there is no protection it could show as on), no region that
        // follows the exit (the agent makes none of its fixes), nothing to uninstall, and no word
        // on the system starting ZoneCloak again (no launchd job does).
        if notInstalled {
            return [
                WindowSection(id: "settings.protection", title: t(.protectionTitle), rows: [.note(notInstalledNote(id: "settings.unavailable"))]),
                look,
                WindowSection(id: "settings.about", title: t(.wAbout), rows: about),
                WindowSection(id: "settings.quit", rows: [.actions(id: "settings.quit.buttons", [quit])]),
            ]
        }

        // Protection: the switch (turning it off asks for a password: the view puts a lock by it,
        // `WindowModel.needsAdministrator`), and what the agent does by itself, with no password.
        var protection: [WindowRow] = []
        if !input.helperAnswers {
            protection.append(.note(NoteItem(id: "settings.unavailable", tone: .attention,
                                             text: t(input.helper == nil ? .settingsNotYet : .settingsUnavailable))))
        }
        let on = input.protection.enabled
        protection.append(.toggle(ToggleItem(id: "settings.enabled", title: t(.protectionToggle), isOn: on, enabled: canAsk,
                                             turnOn: .setEnabled(true), turnOff: .setEnabled(false))))
        let settings = input.automation
        protection.append(.toggle(ToggleItem(id: "settings.notify", title: t(.autoNotifyToggle), isOn: settings.notifications,
                                             turnOn: .setNotifications(true), turnOff: .setNotifications(false))))
        protection.append(.toggle(ToggleItem(id: "settings.autorestart", title: t(.autoRestartToggle), detail: t(.autoRestartCaption),
                                             isOn: settings.restartApps, turnOn: .setAutoRestart(true), turnOff: .setAutoRestart(false))))

        // Region format: the region in force (the country of the VPN location once the agent set
        // it), one line of what follows it, the rest behind the ⓘ.
        var region: [WindowRow] = []
        if let status = input.fixes[.regionFollowsExit] {
            var value = t(Page.fixStatusKey(status))
            if status == .applied, let country = input.regionCountry.flatMap(FixPlan.countryCode),
               let named = Locale(identifier: language == .zhHans ? "zh-Hans" : "en").localizedString(forRegionCode: country) {
                value = named
            }
            region.append(.value(ValueItem(id: "settings.region.now", label: t(.regionNowLabel), value: value, info: t(.regionNote))))
        } else {
            region.append(.note(NoteItem(id: "settings.region.about", text: t(.regionCaption), info: t(.regionNote))))
        }

        var sections = [
            WindowSection(id: "settings.protection", title: t(.protectionTitle), rows: protection),
            WindowSection(id: "settings.region", title: t(.regionTitle), rows: region,
                          footnote: input.fixes[.regionFollowsExit] == nil ? nil : t(.regionCaption)),
            updateSection(),
            look,
            WindowSection(id: "settings.about", title: t(.wAbout), rows: about),
            WindowSection(id: "settings.quit", rows: [.actions(id: "settings.quit.buttons", [
                ActionItem(id: "settings.uninstall.show", title: t(.btnUninstall), action: .showSheet("settings.uninstall")), quit,
            ])], footnote: t(.quitAbout)),
        ]

        // The uninstall command, in a sheet.
        var uninstall: [WindowRow] = []
        let done = ActionItem(id: "settings.uninstall.done", title: t(.btnDone), action: .showSheet(nil))
        if let command = WindowModel.uninstallCommand(repository: input.repository, version: input.version) {
            uninstall.append(.note(NoteItem(id: "settings.uninstall.about", text: t(.uninstallText))))
            uninstall.append(.text(TextItem(id: "settings.uninstall.command", text: command)))
            uninstall.append(.actions(id: "settings.uninstall.buttons", [
                ActionItem(id: "settings.uninstall.copy", title: t(.btnCopyCommand), action: .copy(command)), done,
            ]))
        } else {
            uninstall.append(.note(NoteItem(id: "settings.uninstall.about", text: t(.uninstallElsewhere))))
            uninstall.append(.actions(id: "settings.uninstall.buttons", [done]))
        }
        sections.append(WindowSection(id: "settings.uninstall", title: t(.uninstallTitle), rows: uninstall, sheet: true))
        return sections
    }
}
