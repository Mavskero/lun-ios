import SwiftUI
import WebKit

// The few things a person can change, kept in the app's own defaults. Each
// one says what it does in Settings. What most people want is on from the
// start (Handoff, suggestions, locked private tabs); the rest waits, and
// for now sync with it (SyncDefault.asksFirst).

enum Look: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return Device.pad ? String(localized: "Same as iPad") : String(localized: "Same as iPhone")
        case .light: return String(localized: "Light")
        case .dark: return String(localized: "Dark")
        }
    }

    var scheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// Put on every window, so the app and every sheet over it follow it at
    /// once, back to the iPhone's own included. (SwiftUI's preferred scheme
    /// doesn't let go of a sheet when it goes back to "none".)
    @MainActor func apply() {
        let style: UIUserInterfaceStyle = switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.overrideUserInterfaceStyle = style }
        }
    }
}

/// How long a tab may be left alone before it closes by itself.
enum AutoClose: String, CaseIterable, Identifiable {
    case never, day, week, month

    var id: String { rawValue }

    var title: String {
        switch self {
        case .never: return String(localized: "Never")
        case .day: return String(localized: "After a day")
        case .week: return String(localized: "After a week")
        case .month: return String(localized: "After a month")
        }
    }

    var interval: TimeInterval? {
        switch self {
        case .never: return nil
        case .day: return 86_400
        case .week: return 7 * 86_400
        case .month: return 30 * 86_400
        }
    }
}

@MainActor
final class Prefs: ObservableObject {
    static let shared = Prefs()

    private let store = Store.settings

    /// Light, dark, or whatever the iPhone is: the Mac's default.
    @Published var look: Look {
        didSet {
            store.set(look.rawValue, forKey: "look")
            Sync.shared.put("settings", shared)
        }
    }

    /// What Lun's own rooms (Aura) wear: its own warm one at first.
    @Published var aura: AuraLook {
        didSet { store.set(try? JSONEncoder().encode(aura), forKey: "aura") }
    }

    @Published var engine: Engine {
        didSet {
            store.set(engine.rawValue, forKey: "search.engine")
            Sync.shared.put("settings", shared)
        }
    }

    /// A search address of one's own, with %s where the words go.
    @Published var customEngine: String {
        didSet {
            store.set(customEngine, forKey: "search.custom")
            Sync.shared.put("settings", shared)
        }
    }

    /// Where a custom engine's suggestions come from: an https address with
    /// %s where the words go, the same as the Mac's (SharedSettings.suggest).
    /// Empty, and it has none.
    @Published var customSuggest: String {
        didSet {
            store.set(customSuggest, forKey: "search.custom.suggest")
            Sync.shared.put("settings", shared)
        }
    }

    /// The ad blocker, on as on the Mac.
    @Published var shield: Bool {
        didSet { Shield.shared.enabled = shield }
    }

    /// A site's cookie pop-up answered No (see Autoconsent.swift). Off
    /// unless turned on.
    @Published var refusesCookieBanners: Bool {
        didSet { Autoconsent.on = refusesCookieBanners }
    }

    /// Pages with no dark look of their own darkened while Lun is dark
    /// (see Dusk.swift). Off unless asked for, as on the Mac.
    @Published var darkensPages: Bool {
        didSet { Dusk.shared.on = darkensPages }
    }

    /// Offer the page on screen to one's own Mac, and take up the Mac's.
    /// On unless turned off: it's Apple's own, between one's own devices.
    @Published var handoff: Bool {
        didSet { store.set(handoff, forKey: "handoff") }
    }

    /// Forms filled from Your Info, with a tap on Fill. On, as in Safari;
    /// with nothing in Your Info it never offers.
    @Published var fillForms: Bool {
        didSet { store.set(fillForms, forKey: "autofill") }
    }

    /// Tabs not looked at for a while close by themselves. Off until chosen.
    @Published var autoClose: AutoClose {
        didSet { store.set(autoClose.rawValue, forKey: "tabs.autoclose") }
    }

    /// Private tabs ask for Face ID when Search comes back. On, as in Safari.
    @Published var lockPrivate: Bool {
        didSet { store.set(lockPrivate, forKey: "private.lock") }
    }

    /// What New tab shows before anything is typed: the bookmarks, and the
    /// sites visited most. Both on, as they were; each can be put away (28 Nov,
    /// asked by several testers).
    @Published var startBookmarks: Bool {
        didSet { store.set(startBookmarks, forKey: "start.bookmarks") }
    }
    @Published var startOften: Bool {
        didSet { store.set(startOften, forKey: "start.often") }
    }

    /// The engine's own suggestions while typing. On, as in Safari: it sends
    /// what is typed to the engine before Go, never from a private tab.
    @Published var engineSuggestions: Bool {
        didSet { store.set(engineSuggestions, forKey: "search.suggest") }
    }

    /// Tabs, pins, bookmarks and these settings through one's own iCloud.
    /// Off until its switch is turned on, for now (SyncDefault.asksFirst);
    /// nothing leaves their own iCloud, end to end encrypted. Changed by
    /// `turnSync` alone, so it never goes on without the line that says
    /// somebody turned it on here.
    @Published private(set) var sync: Bool

    /// The switch in Settings. Nothing else turns it on; off is also what
    /// deleting Lun's data from iCloud does, here or on another device.
    func turnSync(_ on: Bool) {
        sync = on
        SyncDefault.write(on, to: store)
        on ? Sync.shared.start() : Sync.shared.stop()
    }

    /// Every tab as a card with a picture of its page (on), or as one line
    /// each, the Mac's way (off).
    @Published var tabCards: Bool {
        didSet { store.set(tabCards, forKey: "tabs.cards") }
    }

    /// With cards on: one big card at a time, swiped across like the
    /// iPhone's own app switcher (on), or the grid, two by two (off, the
    /// default).
    @Published var tabDeck: Bool {
        didSet { store.set(tabDeck, forKey: "tabs.deck") }
    }

    /// On a screen with room for it (an open Duo, an iPad): the Mac's
    /// sidebar, with the pins and the tabs. On unless hidden from
    /// its own button, brought back from the pill held or Settings.
    @Published var sidebar: Bool {
        didSet { store.set(sidebar, forKey: "sidebar") }
    }

    /// On a screen with room for it: Safari's toolbar and row of tabs along
    /// the top (the default), or the Mac's sidebar beside the pill.
    @Published var wideLayout: WideLayout {
        didSet { store.set(wideLayout.rawValue, forKey: "wide.layout") }
    }

    /// With Safari's layout: the sidebar open at the left (from the
    /// toolbar's sidebar button). Closed to begin with, the row of tabs
    /// showing instead.
    @Published var topSidebar: Bool {
        didSet { store.set(topSidebar, forKey: "wide.sidebar") }
    }

    /// The Mac's pins come here (and these go there). Off: this iPhone keeps
    /// pins of its own, and the tabs page has none of the Mac's.
    @Published var syncPins: Bool {
        didSet { store.set(syncPins, forKey: "sync.pins") }
    }

    /// Which of the Mac's spaces' pins the iPhone shows; nil for the first.
    @Published var syncSpace: String? {
        didSet { store.set(syncSpace, forKey: "sync.space") }
    }

    /// The welcome has been seen.
    @Published var welcomed: Bool {
        didSet { store.set(welcomed, forKey: "welcomed") }
    }

    /// Lun has asked, once, to be the default browser (DefaultAsk).
    @Published var askedDefault: Bool {
        didSet { store.set(askedDefault, forKey: "default.asked") }
    }

    var searchTemplate: String { engine.template(custom: customEngine) }

    private init() {
        look = store.string(forKey: "look").flatMap(Look.init) ?? .system
        aura = store.data(forKey: "aura").flatMap { try? JSONDecoder().decode(AuraLook.self, from: $0) } ?? AuraLook()
        engine = store.string(forKey: "search.engine").flatMap(Engine.init) ?? Engine.standard
        customEngine = store.string(forKey: "search.custom") ?? ""
        customSuggest = store.string(forKey: "search.custom.suggest") ?? ""
        shield = Shield.shared.enabled
        refusesCookieBanners = Autoconsent.on
        darkensPages = Dusk.shared.on
        handoff = store.object(forKey: "handoff") as? Bool ?? true
        fillForms = store.object(forKey: "autofill") as? Bool ?? true
        autoClose = store.string(forKey: "tabs.autoclose").flatMap(AutoClose.init) ?? .never
        lockPrivate = store.object(forKey: "private.lock") as? Bool ?? true
        startBookmarks = store.object(forKey: "start.bookmarks") as? Bool ?? true
        startOften = store.object(forKey: "start.often") as? Bool ?? true
        engineSuggestions = store.object(forKey: "search.suggest") as? Bool ?? true
        welcomed = store.bool(forKey: "welcomed")
        askedDefault = store.bool(forKey: "default.asked")
        sync = SyncDefault.on(store)
        syncSpace = store.string(forKey: "sync.space")
        syncPins = store.object(forKey: "sync.pins") as? Bool ?? true
        tabCards = store.object(forKey: "tabs.cards") as? Bool ?? true
        tabDeck = store.bool(forKey: "tabs.deck")
        sidebar = store.object(forKey: "sidebar") as? Bool ?? true
        wideLayout = store.string(forKey: "wide.layout").flatMap(WideLayout.init) ?? .tabBar
        topSidebar = store.bool(forKey: "wide.sidebar")
    }
}
