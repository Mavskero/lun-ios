import SwiftUI
import WebKit

/// The one thing on a page: where you are, and how many pages are open.
///
/// At the bottom because that is where a thumb is. Every way in starts here:
/// tap to type, drag sideways to walk the tabs, drag up for all of them, hold
/// for the page's own menu. While the page scrolls it folds down to the site's
/// name, following the page rather than a timer, and a tap opens it again.
struct Pill: View {
    @ObservedObject var tab: Tab
    @ObservedObject var chrome: Chrome
    let count: Int
    /// Shown instead of this page's site while a walk is far enough to land
    /// somewhere else.
    var heading: String?
    let space: Namespace.ID

    var type: () -> Void
    var tabs: () -> Void
    var hold: () -> Void
    var closeAll: () -> Void = {}
    var walk: (CGFloat) -> Void
    var walked: (CGFloat, CGFloat) -> Void
    var lift: (CGFloat) -> Void
    var lifted: (CGFloat, CGFloat) -> Void
    /// Whether the pill's shape is the one the field takes its place from
    /// (on a page), or the one that follows the field's (while typing).
    var source = true
    /// How far the tabs are up: 0 on a page, 1 over the tabs, where the
    /// pill is New tab, Back has gone by the side and Tabs is Bookmarks.
    var morph: CGFloat = 0
    /// The tabs are up: taps and drags are theirs.
    var over = false
    var newTab: () -> Void = {}
    /// New tab makes a private one: the private side of the tabs shows.
    var newPrivate = false
    /// A new tab of the given kind, private or not: what holding Tabs or
    /// New tab over the tabs opens without a trip to the switch at the top
    /// of the tabs.
    var newKind: (Bool) -> Void = { _ in }
    /// Tabs held on a page: its menu, New tab first.
    var tabsMenu: () -> Void = {}
    /// The Duo's column beside the camera, where Back and Tabs stand.
    var rail = Rail()
    var bookmarks: () -> Void = {}
    /// Over the tabs, when another device has tabs open: Tabs turns into
    /// Other devices instead of leaving its room to New tab.
    var others: (() -> Void)? = nil

    private enum Axis { case none, walk, lift, ignored }
    @State private var axis: Axis = .none
    /// When a finger on the open bar started to move: it may still turn out
    /// to be a tap that slipped (Slip).
    @State private var slipping: TimeInterval?
    /// Where the address stands in the window. In a box: it changes on
    /// every frame of a fold, and nothing is drawn from it.
    private final class Place { var rect = CGRect.null }
    @State private var place = Place()
    /// Where the glass of the three pieces is named, so that on iOS 26 the
    /// side buttons melt into the pill and out of it again.
    @Namespace private var glass

    /// How far the bar has folded, following the page as Safari's does: 0
    /// open, 1 the small capsule with the site's name alone.
    private var f: CGFloat { chrome.fold }
    private var tucked: Bool { f > 0.5 }
    /// The site's name at the folded size, measured, so the capsule can
    /// close in around it.
    @State private var nameWidth: CGFloat = 80

    var body: some View {
        GeometryReader { geo in
            // Open: between the two buttons; with a rail, from the far edge
            // to the rail, its buttons standing in it.
            let between = 16 + Metrics.pill + 8
            let openL = rail.on ? (rail.leading ? rail.width + 8 : 16) : between
            let openR = rail.on ? (rail.leading ? 16 : rail.width + 8) : between
            // On the Duo, fold inside the page. Even the longest domain
            // must leave the rail and the Tabs button's tap area clear.
            let folded = Self.foldedInsets(width: geo.size.width, name: nameWidth, rail: rail)
            let l0 = openL + (folded.leading - openL) * f
            let r0 = openR + (folded.trailing - openR) * f
            // Over the tabs, Tabs' room is the pill's: New tab reaches the
            // edge where the thumb that opened the tabs already is.
            let tabsLeading = rail.on && rail.leading
            let l = tabsLeading ? l0 + (16 - l0) * morph : l0
            let r = tabsLeading || keepsRight ? r0 : r0 + (16 - r0) * morph
            ZStack(alignment: .bottom) {
                address
                    .padding(.leading, l)
                    .padding(.trailing, r)
                    .offset(y: rail.on ? 6 * f : 0)
                if rail.on {
                    tabsButton
                        .padding(rail.edge, rail.inset)
                        .frame(maxWidth: .infinity, alignment: rail.alignment)
                } else if f < 0.5 {
                    buttons
                        .opacity(Double(max(0, 1 - f * 2)))
                        .scaleEffect(1 - 0.12 * f, anchor: .bottom)
                        .allowsHitTesting(!tucked)
                        .accessibilityHidden(tucked)
                }
            }
            // One glass for the three: each on its own turned light or dark
            // by what was under it alone, and a dark headline under the
            // pill left it black between two white buttons.
            .glassTogether()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: Metrics.pill)
        .padding(.bottom, rail.on ? 8 : 8 - 6 * f)
        .contentShape(Rectangle())
        .gesture(Pan(action: pan))
        // Folded, the bar is small: a tap anywhere about it opens it again,
        // not only one that lands on the capsule itself.
        .gesture(Tap { if tucked { chrome.expand(over: tab) } })
        // Held folded, it opens and its menu with it, as when it's open.
        .gesture(Hold {
            guard !over else { return }
            Feel.nudge()
            if tucked { chrome.expand(over: tab) }
            hold()
        })
    }

    static func foldedInsets(width: CGFloat, name: CGFloat, rail: Rail) -> EdgeInsets {
        let column = rail.on ? rail.width : 0
        let inset = max(16, (width - column - name - 36) / 2)
        return EdgeInsets(top: 0, leading: inset + (rail.leading ? column : 0),
                          bottom: 0, trailing: inset + (rail.leading ? 0 : column))
    }

    private var buttons: some View {
        HStack(spacing: 0) {
            back.offset(x: -28 * f)
            Spacer(minLength: 0)
            tabsButton.offset(x: 28 * f)
        }
        .padding(.horizontal, 16)
    }

    /// Back on a page, Bookmarks over the tabs: one button, its icon turning.
    private var back: some View {
        side("chevron.left", morph > 0.5 ? "Bookmarks" : "Back",
             strength: tab.canGoBack ? 1 : 0.35 + 0.65 * Double(morph),
             other: "book", turn: morph) {
            if over {
                bookmarks()
            } else if tab.canGoBack {
                Feel.tick()
                tab.back()
            }
        }
    }

    /// Tabs, melting into New tab as the pill reaches it. Still there to
    /// the finger: tapped twice, it opens the tabs, then a new one.
    /// Gone, not only see-through, once the pill has taken its place: in
    /// the glass container a see-through button kept its glass, sat at the
    /// end of New tab and, tapped, opened one more new tab.
    /// Tabs stays, as Other devices, over the tabs: not on a Duo's rail.
    private var keepsRight: Bool { others != nil && !rail.on }

    @ViewBuilder private var tabsButton: some View {
        if keepsRight, let others {
            side("square.on.square", morph > 0.5 ? "Other devices" : "Tabs",
                 other: "laptopcomputer", turn: morph) {
                if over { others() } else { tabs() }
            }
            .accessibilityValue(Text(morph > 0.5 ? "" : "\(count)"))
            .modifier(HoldTabs(on: !over, over: over, privately: other, open: newKind, menu: tabsMenu))
        } else if morph < 0.62 {
            side("square.on.square", "Tabs") {
                if over { newTab() } else { tabs() }
            }
            .opacity(Double(max(0, 1 - morph * 1.6)))
            .scaleEffect(1 - 0.25 * morph)
            .accessibilityValue(Text("\(count)"))
            .modifier(HoldTabs(on: true, over: over, privately: other, open: newKind, menu: tabsMenu))
        }
    }

    /// The other kind of new tab, held for over the tabs: private from the
    /// ordinary tabs, ordinary from the private ones. Asked for on
    /// TestFlight: the switch at the top of the tabs was a long way from
    /// the thumb.
    private var other: Bool { over ? !newPrivate : !tab.isPrivate }

    private var address: some View {
        let height = Metrics.pill - (Metrics.pill - Metrics.pillFolded) * f
        // Everything before the name gives its room back as the bar folds,
        // with the finger: no step where it would vanish all at once.
        return ZStack {
        HStack(spacing: 0) {
            if heading == nil, tab.isPrivate {
                Image(systemName: "eyeglasses")
                    .font(.scaled(12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .collapsing(f)
            }
            if heading == nil, !tab.isBlank {
                Group {
                    if tab.loading {
                        Ring()
                    } else {
                        Mark(icon: tab.icon, letter: tab.letter, size: 15)
                    }
                }
                .collapsing(f)
            }
            if heading == nil, tab.address?.scheme?.lowercased() == "http" {
                // Safari's word for a page sent in the clear.
                Text("Not secure")
                    .font(.scaled(13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .collapsing(f)
            }
            Text(heading ?? tab.short)
                .font(.scaled(15.5 - 3 * f))
                .foregroundStyle(tab.isBlank && heading == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .truncationMode(.middle)
                .id(heading ?? tab.short)
                .transition(.opacity)
        }
        .modifier(Handover(t: morph, leaving: true, shrink: 0.08))
        Label(newPrivate ? "New private tab" : "New tab", systemImage: newPrivate ? "eyeglasses" : "plus")
            .labelStyle(.titleAndIcon)
            .font(.scaled(15, weight: .medium))
            .foregroundStyle(.primary)
            .modifier(Handover(t: morph, leaving: false, shrink: 0.08))
            .accessibilityHidden(morph < 0.5)
        }
        .padding(.horizontal, 14 - 4 * f)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background {
            // The name at its folded size, never shown: how narrow the
            // capsule may get.
            Text(heading ?? tab.short)
                .font(.scaled(12.5))
                .lineLimit(1)
                .fixedSize()
                .hidden()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { nameWidth = $0 }
        }
        .glass(Capsule(), interactive: true, else: .clear)
        .background { if #unavailable(iOS 26.0) { Glass(shape: Capsule()) } }
        .overlay(alignment: .bottom) {
            // The loading line lives in the pill, along its foot, where the
            // eye already is.
            Loading(tab: tab).clipShape(Capsule()).allowsHitTesting(false)
        }
        // The whole pill, its words with it, takes the field's place and
        // gives it back: the words travel with the capsule, not after it.
        .matchedGeometryEffect(id: "pill", in: space, isSource: source)
        .contentShape(Capsule())
        .contentShape(.hoverEffect, Capsule())
        .hoverEffect(.highlight)
        // Over the tabs it's New tab: held, the other kind (the bar's own
        // hold, the page's menu, is for a page only).
        .modifier(HoldForOther(on: over, privately: other, open: newKind))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { [place] in place.rect = $0 }
        .gesture(Tap(action: tapped))
        .animation(Motion.quick, value: heading)
    }

    private func tapped() {
        if over {
            newTab()
        } else if tucked {
            chrome.expand(over: tab)
        } else {
            type()
        }
    }

    /// A round glass button either side of the pill: Back on the left, as in
    /// Safari, every tab on the right. White on the glass; dimmed when there
    /// is nowhere to go.
    private func side(_ symbol: String, _ name: LocalizedStringKey, strength: Double = 1, other: String? = nil, turn: CGFloat = 0, action: @escaping () -> Void) -> some View {
        // One button, its icon turning into the other one's.
        ZStack {
            Image(systemName: symbol)
                .modifier(Handover(t: other == nil ? 0 : turn, leaving: true, shrink: 0.3))
            if let other {
                Image(systemName: other)
                    .modifier(Handover(t: turn, leaving: false, shrink: 0.3))
            }
        }
            .font(.scaled(17, weight: .medium))
            .foregroundStyle(.primary)
            .opacity(strength)
            .frame(width: Metrics.pill, height: Metrics.pill)
            .glass(Circle(), interactive: true, else: .clear)
            .background { if #unavailable(iOS 26.0) { Glass(shape: Circle()) } }
            // An iPad's pointer lights the circle it's over.
            .contentShape(.hoverEffect, Circle())
            .hoverEffect(.highlight)
            // The whole corner answers, not only the circle: a thumb
            // reaching for it lands around it as often as on it.
            .padding(8)
            .contentShape(Rectangle())
            .gesture(Tap(action: action))
            .padding(-8)
            .accessibilityLabel(name)
            .accessibilityAddTraits(.isButton)
    }

    private func pan(_ recognizer: Pan.Recognizer) {
        let moved = recognizer.translation(in: nil)
        let speed = recognizer.velocity(in: nil)
        // From where the finger came down, not from where the drag began.
        let now = recognizer.location(in: nil), down = recognizer.down ?? now
        let slid = CGPoint(x: now.x - down.x, y: now.y - down.y)
        let held = slipping.map { ProcessInfo.processInfo.systemUptime - $0 }
        switch recognizer.state {
        case .began:
            axis = .none
            // The buttons beside the address are the bar's too: a slip that
            // began on one of them isn't a tap on the address.
            slipping = !tucked && place.rect.contains(down) ? ProcessInfo.processInfo.systemUptime : nil
            if chrome.fold > 0 { chrome.expand(over: tab) }
        case .changed:
            // One gesture, one direction: whichever the finger set off in.
            // Decided on the first real movement — a pan can begin at zero.
            if axis == .none, max(abs(moved.x), abs(moved.y)) > 3,
               !Slip.mayBeTap(moved: slid, held: held) {
                if over {
                    // Over the tabs the bar is New tab: a drag on it goes
                    // nowhere. Only a card, pulled down, goes back to a page.
                    axis = .ignored
                } else {
                    axis = abs(moved.x) > abs(moved.y) ? .walk : (moved.y < 0 ? .lift : .ignored)
                }
            }
            switch axis {
            case .walk: walk(moved.x)
            case .lift: lift(moved.y)
            case .none, .ignored: break
            }
        case .ended, .cancelled, .failed:
            switch axis {
            case .walk: walked(moved.x, speed.x)
            case .lift: lifted(moved.y, speed.y)
            case .none:
                if recognizer.state == .ended, Slip.mayBeTap(moved: slid, held: held) { tapped() }
            case .ignored: break
            }
            axis = .none
            slipping = nil
        default:
            break
        }
    }
}

/// A tap whose finger slid a little. iOS stops calling it a tap at about 10
/// points, and the bar's drag took it from there and did nothing with it: the
/// address seemed deaf every so often. Short in way and time, it is a tap.
enum Slip {
    static let reach: CGFloat = 20
    static let time: TimeInterval = 0.3

    /// `held` is how long ago the finger started to move; nil where a drag
    /// is only ever a drag.
    static func mayBeTap(moved: CGPoint, held: TimeInterval?) -> Bool {
        guard let held else { return false }
        return held < time && hypot(moved.x, moved.y) < reach
    }
}

/// The pill's surface. On iOS 26, Liquid Glass: the system's own glass,
/// bending the page under it and answering the finger. Before, the ground,
/// a little see-through over a blur of the page.
struct Glass<S: InsettableShape>: View {
    let shape: S
    var shadow: CGFloat = 1

    var body: some View {
        if #available(iOS 26.0, *) {
            Color.clear.glassEffect(.regular.interactive(), in: shape)
        } else {
            shape
                .fill(.regularMaterial)
                .overlay(shape.fill(Palette.ground.opacity(0.72)))
                .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 1))
                .shadow(color: .black.opacity(0.08 * shadow), radius: 20, y: 6)
        }
    }
}

extension View {
    /// The pill's own glass, named so that pieces in one container melt
    /// together; before iOS 26, the old surface.
    @ViewBuilder
    func surface<S: InsettableShape>(_ shape: S, id: String, in space: Namespace.ID) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: shape).glassEffectID(id, in: space)
        } else {
            background(Glass(shape: shape))
        }
    }

    /// Glass pieces read the page together, and so turn light or dark
    /// together; before iOS 26, nothing.
    @ViewBuilder
    func glassTogether() -> some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 0) { self }
        } else {
            self
        }
    }

    /// Liquid Glass in this shape on iOS 26; the given colour before.
    @ViewBuilder
    /// `solid`: how much of the ground lies under the glass, for words over
    /// a busy page: a menu at full clear glass let a big logo or a photo
    /// read through its rows (28 Nov).
    func glass<S: Shape>(_ shape: S, interactive: Bool = false, solid: Double = 0, else fallback: Color = Palette.ground) -> some View {
        if #available(iOS 26.0, *) {
            background(Palette.ground.opacity(solid), in: shape)
                .glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(fallback, in: shape)
        }
    }
}

/// Held, a new tab of the other kind; for VoiceOver, the same as an action.
/// Off, its hold is switched off, so the bar's own (the page's menu) has it.
private struct HoldForOther: ViewModifier {
    let on: Bool
    let privately: Bool
    let open: (Bool) -> Void

    // Always the same view, switched on and off: put in and taken out, the
    // pill would be a new view each time the tabs came up.
    func body(content: Content) -> some View {
        content
            .gesture(Hold(enabled: on) { Feel.nudge(); open(privately) })
            .accessibilityActions {
                if on {
                    Button(privately ? "New private tab" : "New tab") { open(privately) }
                }
            }
    }
}

/// Tabs held: on a page its menu (TabsMenu), as Safari's Tabs button has,
/// since a new tab from a page took a trip through the tabs (TestFlight);
/// over the tabs, the other kind of new tab at once.
private struct HoldTabs: ViewModifier {
    let on: Bool
    let over: Bool
    let privately: Bool
    let open: (Bool) -> Void
    let menu: () -> Void

    func body(content: Content) -> some View {
        content
            .gesture(Hold(enabled: on) {
                Feel.nudge()
                if over { open(privately) } else { menu() }
            })
            .accessibilityActions {
                if on, over {
                    Button(privately ? "New private tab" : "New tab") { open(privately) }
                } else if on {
                    Button("New tab") { open(false) }
                    Button("New private tab") { open(true) }
                }
            }
    }
}

/// Tabs' own menu, held from a page, over the Tabs button: a new tab of
/// either kind, or this one closed, without going through the tabs.
struct TabsMenu: View {
    @ObservedObject var browser: Browser
    @ObservedObject var tab: Tab
    var done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            row("plus.square.on.square", "New tab") { browser.newTab() }
            line
            row("eyeglasses", "New private tab") { browser.newTab(private: true) }
            line
            row("arrow.down.circle", "Downloads") { browser.showingDownloads = true }
            line
            row("xmark", "Close Tab") { browser.close(tab) }
        }
        // A row's highlight stays inside the box: inset, and rounded with
        // its corner less the inset, so the two curves run side by side.
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(6)
        .frame(width: 240)
        .background {
            Aura().opacity(0.82)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .glass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .modifier(Edge(radius: 22))
    }

    private var line: some View {
        Rectangle().fill(Palette.hairline).frame(height: 1).padding(.leading, 54)
    }

    private func row(_ symbol: String, _ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button {
            Feel.tick()
            done()
            action()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.scaled(16))
                    .frame(width: 22)
                Text(title).font(.scaled(16))
                Spacer()
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 18)
            .frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
    }
}

/// How far the page has come, as a hairline along the pill's foot.
private struct Loading: View {
    @ObservedObject var tab: Tab

    var body: some View {
        GeometryReader { geo in
            Rectangle()
                .fill(Palette.ink.opacity(0.55))
                .frame(width: geo.size.width * tab.progress, height: 2)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .animation(.easeOut(duration: 0.22), value: tab.progress)
        }
        .opacity(tab.loading ? 1 : 0)
        .animation(.easeOut(duration: 0.3), value: tab.loading)
        .allowsHitTesting(false)
    }
}

/// The page's own menu, out of the held pill.
struct Held: View {
    @ObservedObject var browser: Browser
    @ObservedObject var tab: Tab
    @ObservedObject private var sites = Sites.shared
    @ObservedObject private var bookmarks = Bookmarks.shared
    var done: () -> Void

    private var zoom: Double { tab.textZoom }

    var body: some View {
        // Whole when it fits; scrolling, Back first, on a screen too short
        // for every row (an open Duo is 669 points high).
        ViewThatFits(in: .vertical) {
            rows
            ScrollView { rows }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
        }
        // A phone's width at most: across a Duo's whole screen the rows
        // were a long way from their words.
        .frame(maxWidth: 440)
        // The colour chosen in Settings › Appearance, as the field's veil
        // wears it: at the same share the plain ground stood at, so the
        // rows read over a busy page as they did.
        .background {
            Aura().opacity(0.82)
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
        .glass(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .modifier(Edge(radius: 26))
        .padding(.horizontal, 16)
    }

    /// Arc's shape, in Lun's greys: where you are and the arrows round it,
    /// the four things done most as tiles under the thumb, then the rest
    /// in one quiet group, and Close Tab on its own.
    private var rows: some View {
        VStack(spacing: 10) {
            here
            HStack(spacing: 8) {
                tile("doc.plaintext", tab.reading ? "Leave Reader" : "Reader", on: tab.reading) { browser.read(tab) }
                tile("text.magnifyingglass", "Find") { browser.find(tab) }
                tile("link", "Copy", enabled: !tab.isBlank) { browser.copyAddress(tab) }
                tile("square.and.arrow.up", "Share") { browser.share(tab) }
            }
            VStack(spacing: 0) {
                if !tab.isBlank {
                    sizes
                    line
                }
                item("doc.on.clipboard", "Paste and go",
                     enabled: UIPasteboard.general.hasStrings || UIPasteboard.general.hasURLs) { browser.pasteAndGo() }
                if !tab.isBlank {
                    line
                    item("eye.slash", "Hide Elements") { browser.zap(tab) }
                    line
                    item("slider.horizontal.3", "This site") { browser.siteSheet = true }
                }
                line
                item(tab.pin != nil ? "pin.slash" : "pin", tab.pin != nil ? "Unpin" : "Pin") { browser.pin(tab) }
                if browser.roomy, !Prefs.shared.sidebar {
                    line
                    item("sidebar.left", "Show Sidebar") { Prefs.shared.sidebar = true }
                }
            }
            .background(Palette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            item("xmark", "Close Tab") { browser.close(tab) }
                .background(Palette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .padding(12)
    }

    /// Back and forward either side of the site's name, Bookmarks and
    /// Reload at the other end: one capsule, as the address is.
    private var here: some View {
        HStack(spacing: 0) {
            arrow("chevron.left", enabled: tab.canGoBack, list: tab.web.backForwardList.backList.reversed()) { tab.back() }
            arrow("chevron.right", enabled: tab.canGoForward, list: tab.web.backForwardList.forwardList) { tab.forward() }
            Text(tab.isBlank ? String(localized: "New tab") : (tab.address.map { Address.host($0) } ?? tab.title))
                .font(.scaled(15, weight: .medium))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
            if let url = tab.address, !tab.isPrivate {
                let kept = bookmarks.contains(url)
                round(kept ? "book.fill" : "book", kept ? "In Bookmarks" : "Add to Bookmarks") {
                    if kept {
                        browser.showingBookmarks = true
                    } else {
                        Bookmarks.shared.add(url, title: tab.title)
                        browser.say(String(localized: "Added to Bookmarks"))
                    }
                }
            }
            round(tab.loading ? "xmark" : "arrow.clockwise", tab.loading ? "Stop" : "Reload") {
                tab.loading ? tab.stop() : tab.reload()
            }
        }
        .padding(.horizontal, 4)
        .background(Palette.ink.opacity(0.05), in: Capsule())
    }

    /// One of the small round buttons in the address capsule.
    private func round(_ symbol: String, _ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button {
            Feel.tick()
            action()
            done()
        } label: {
            Image(systemName: symbol)
                .font(.scaled(16, weight: .medium))
                .foregroundStyle(Palette.ink)
                .frame(width: 44, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
    }

    /// A square under the thumb: the symbol large, its word below.
    private func tile(_ symbol: String, _ title: LocalizedStringKey, enabled: Bool = true, on: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button {
            Feel.tick()
            action()
            done()
        } label: {
            VStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.scaled(21))
                    .frame(height: 26)
                Text(title)
                    .font(.scaled(12, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(enabled ? (on ? Palette.ground : Palette.ink) : Palette.off)
            .frame(maxWidth: .infinity)
            .frame(height: 78)
            .background(on ? Palette.ink : Palette.ink.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(Squeezed())
        .disabled(!enabled)
    }

    private var line: some View {
        Rectangle().fill(Palette.hairline).frame(height: 1).padding(.leading, 54)
    }

    /// The text size, smaller and larger, and the size now: tapping it
    /// goes back to 100 %. Kept for the site.
    private var sizes: some View {
        HStack(spacing: 0) {
            Button {
                Feel.tick()
                browser.zoom(tab, step: -1)
            } label: {
                Text("A").font(.scaled(13)).frame(maxWidth: .infinity).frame(height: 46).contentShape(Rectangle())
            }
            .buttonStyle(Pressed())
            Button {
                Feel.tick()
                browser.zoom(tab, step: 0)
            } label: {
                Text("\(Int((zoom * 100).rounded())) %")
                    .font(.scaled(14))
                    .monospacedDigit()
                    .foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity).frame(height: 46).contentShape(Rectangle())
            }
            .buttonStyle(Pressed())
            Button {
                Feel.tick()
                browser.zoom(tab, step: 1)
            } label: {
                Text("A").font(.scaled(19)).frame(maxWidth: .infinity).frame(height: 46).contentShape(Rectangle())
            }
            .buttonStyle(Pressed())
        }
        .foregroundStyle(Palette.ink)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Text size")
    }

    /// Back or forward; held, every page that way.
    private func arrow(_ name: String, enabled: Bool, list: [WKBackForwardListItem], action: @escaping () -> Void) -> some View {
        Button {
            Feel.tick()
            action()
            done()
        } label: {
            Image(systemName: name)
                .font(.scaled(17, weight: .medium))
                .foregroundStyle(enabled ? Palette.ink : Palette.off)
                .frame(width: 44)
                .frame(height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .contextMenu {
            ForEach(Array(list.prefix(20).enumerated()), id: \.offset) { _, item in
                Button {
                    tab.web.go(to: item)
                    done()
                } label: {
                    Text(item.title?.isEmpty == false ? item.title! : Address.pretty(item.url))
                }
            }
        }
    }

    private func item(_ symbol: String, _ title: LocalizedStringKey, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button {
            Feel.tick()
            action()
            done()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.scaled(16))
                    .frame(width: 22)
                Text(title).font(.scaled(16))
                Spacer()
            }
            .foregroundStyle(enabled ? Palette.ink : Palette.off)
            .padding(.horizontal, 18)
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .disabled(!enabled)
    }
}

/// A row that greys while a finger is on it, the way the Mac's rows do under
/// the pointer.
struct Pressed: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Palette.hover : Color.clear)
    }
}

/// A tile that gives a little under the finger, as Arc's do.
struct Squeezed: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(Motion.quick, value: configuration.isPressed)
    }
}

/// Before iOS 26, the hairline and shadow that stand in for glass.
private struct Edge: ViewModifier {
    let radius: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Palette.hairline, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.12), radius: 30, y: 10)
        }
    }
}

/// A piece of the pill that folds away with the bar: it fades, shrinks and
/// hands back its width and the gap after it, all in step with the fold.
private struct Collapsing: ViewModifier {
    let fold: CGFloat
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        let keep = max(0, 1 - fold)
        content
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .scaleEffect(0.6 + 0.4 * keep, anchor: .center)
            .opacity(Double(max(0, 1 - fold * 1.6)))
            .frame(width: (width + 7) * keep, alignment: .leading)
            .clipped()
    }
}

extension View {
    func collapsing(_ fold: CGFloat) -> some View { modifier(Collapsing(fold: fold)) }
}

/// One thing giving way to another as `t` goes from 0 to 1: the leaving one
/// gone by half way, the coming one only from there. Worked out on every
/// frame of the motion: left to SwiftUI, the end opacities were blended
/// straight, and half way both showed at once, one over the other.
struct Handover: ViewModifier, Animatable {
    var t: CGFloat
    let leaving: Bool
    let shrink: CGFloat

    var animatableData: CGFloat {
        get { t }
        set { t = newValue }
    }

    func body(content: Content) -> some View {
        let p = max(0, min(1, t))
        return content
            .opacity(Double(leaving ? max(0, 1 - p * 2) : max(0, p * 2 - 1)))
            .scaleEffect(leaving ? 1 - shrink * p : 1 - shrink + shrink * p)
    }
}

/// The two arrows move as a single control. Measure from the physical
/// top and leave room for Downloads and Tabs on short screens.
struct RailNavigation: View {
    @ObservedObject var tab: Tab
    let browser: Browser
    let height: CGFloat
    let bottom: CGFloat
    private static let gap: CGFloat = 10

    static func top(height: CGFloat, bottom: CGFloat, blank: Bool = false) -> CGFloat {
        let group = blank ? TabGroupPicker.railHeight : 2 * Metrics.pill + gap
        let last = height - bottom - (2 * Metrics.pill + 22) - gap - group
        return max(0, min(height * 0.618 - group / 2, last))
    }

    var body: some View {
        Group {
            if tab.isBlank {
                TabGroupPicker(browser: browser, vertical: true, startPage: true)
            } else {
                VStack(spacing: Self.gap) {
                    arrow("chevron.left", "Back", enabled: tab.canGoBack) { tab.back() }
                    arrow("chevron.right", "Forward", enabled: tab.canGoForward) { tab.forward() }
                }
            }
        }
        .padding(.top, Self.top(height: height, bottom: bottom, blank: tab.isBlank))
        .buttonStyle(.plain)
        .font(.scaled(17, weight: .medium))
        .foregroundStyle(.primary)
    }

    private func arrow(_ symbol: String, _ title: LocalizedStringKey, enabled: Bool,
                       action: @escaping () -> Void) -> some View {
        Button {
            Feel.tick()
            action()
        } label: {
            Image(systemName: symbol)
                .opacity(enabled ? 1 : 0.35)
                .frame(width: Metrics.pill, height: Metrics.pill)
                .contentShape(Circle())
        }
        .disabled(!enabled)
        .glass(Circle(), interactive: true, else: Palette.wash)
        .accessibilityLabel(title)
    }
}
