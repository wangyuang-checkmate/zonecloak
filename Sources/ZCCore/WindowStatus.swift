import Foundation

// The status summary of the window (0.4.2): what the hero card at the top of the Overview and the
// pill in the sidebar say. (The status menu keeps its plain bold header line: macOS 27 hides the
// images of menu items, so an emblem there would not show.) It adds no information to what the
// Overview says in words; it says it shorter, in one place, so that every surface agrees:
// - the emblem is the state in one of six kinds, for a symbol and a colour (the text says it too);
// - the label is a word or two, for the pill;
// - the zone is named only where the Overview's exit section names it (a confirmed exit, or an
//   administrator's zone), with what it is ("VPN exit", "Set by hand").

/// A zone as the summary names it: "Tokyo · UTC+9", and what kind of zone it is.
public struct ZoneSummary: Equatable, Sendable {
    public var zone: ZoneID
    /// The place, in the window's language ("Tokyo", "东京").
    public var city: String
    /// "UTC+9"; empty when the system does not know the zone.
    public var offset: String
    /// What the zone is: the VPN exit's, or set by hand.
    public var caption: String

    public init(zone: ZoneID, city: String, offset: String, caption: String) {
        self.zone = zone
        self.city = city
        self.offset = offset
        self.caption = caption
    }

    /// "Tokyo · UTC+9"; a zone that is its own offset ("UTC") is written once.
    public var line: String {
        offset.isEmpty || offset == city ? city : "\(city) · \(offset)"
    }
}

/// How the protection stands, in short.
public struct StatusSummary: Equatable, Sendable {
    /// The kind of state, for the symbol and colour of the hero and the pill.
    public enum Emblem: String, Equatable, Sendable, CaseIterable {
        /// The protected apps run and everything is in order.
        case protected
        /// The protected apps are stopped.
        case frozen
        /// Something is under way (the helper is being reached, the apps go on in a moment).
        case working
        /// Protection is switched off.
        case off
        /// Something wants doing, nothing is stopped.
        case attention
        /// ZoneCloak cannot protect anything as it stands (not installed, the helper is silent).
        case problem
    }

    public var emblem: Emblem
    /// A word or two ("Protected", "Frozen").
    public var label: String
    public var zone: ZoneSummary?

    public init(emblem: Emblem, label: String, zone: ZoneSummary? = nil) {
        self.emblem = emblem
        self.label = label
        self.zone = zone
    }

    /// The summary as one line of the text form: "~ Protected · VPN exit: Tokyo · UTC+9".
    public var rendered: String {
        "~ " + label + (zone.map { " · \($0.caption): \($0.line)" } ?? "")
    }
}

extension Page {
    static func emblem(_ headline: ProtectionHeadline) -> (StatusSummary.Emblem, StringKey) {
        switch headline {
        case .protected: return (.protected, .pillProtected)
        case .frozen, .frozenByAgent: return (.frozen, .pillFrozen)
        case .thawing: return (.working, .pillResuming)
        case .connecting: return (.working, .pillConnecting)
        case .off: return (.off, .pillOff)
        case .nothingProtected: return (.attention, .pillNoApps)
        case .sessionEnding: return (.attention, .pillEnding)
        case .notInstalled: return (.problem, .pillNotInstalled)
        case .helperSilent: return (.problem, .pillNoHelper)
        }
    }

    /// The zone the exit section names, if it names one.
    var summaryZone: ZoneSummary? {
        let zone: ZoneID
        let caption: String
        switch exitShown {
        case .confirmed(let confirmed):
            (zone, caption) = (confirmed, t(.exitTitle))
        case .manual(let manual?):
            (zone, caption) = (manual, t(.heroZoneManual))
        default:
            return nil
        }
        return ZoneSummary(zone: zone, city: ZoneCatalog.label(for: zone, language: language), offset: offset(zone), caption: caption)
    }

    func statusSummary() -> StatusSummary {
        let (emblem, key) = Page.emblem(headline)
        return StatusSummary(emblem: emblem, label: t(key), zone: summaryZone)
    }
}
