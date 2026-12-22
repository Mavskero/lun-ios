import SwiftUI

// The inner screen of an open iPhone Duo (and an iPad), laid out as Safari
// lays out a wide screen: a toolbar along the top — Back, Forward and
// Bookmarks at the left, the address in the middle, New tab and Tabs at the
// right — and the tabs under it in a row, one tab to a strip. The page runs
// the whole width under them. The pill and the Duo's rail are a narrow
// screen's; here they stand down (Settings › Wide screen layout keeps the
// sidebar for whoever prefers it).

enum WideLayout: String, CaseIterable, Identifiable {
    case tabBar, sidebar
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .tabBar: "Tab bar, like Safari"
        case .sidebar: "Sidebar"
        }
    }
}

struct TopBar: View {
    @ObservedObject var browser: Browser
    @ObservedObject var chrome: Chrome
    /// The safe area round the bar: the status bar above it, and the column
    /// the clock stands in beside it on a Duo.
    var insets: EdgeInsets
    /// The sidebar is open beside it: the tabs are listed there, so the row
    /// of them here goes, and the bar starts at the sidebar's edge.
    var sidebar = false
    /// The window's own buttons (close, tile, more) in the bar's leading
    /// corner when the system shows them: measured on the bar itself, since
    /// they stand at the sidebar's edge while it is open.
    @State private var corner: CGFloat = 0

    static let toolbar: CGFloat = 56
    static let strip: CGFloat = 38

    /// A Duo's clock stands in a column at the side, the time over the
    /// signal: the toolbar lines up with the time, and the bar reaches down
    /// past the signal so the page never runs under it.
    private var clockColumn: Bool { insets.trailing > 40 || insets.leading > 40 }

    private var strip: Bool {
        !sidebar && browser.tabs.filter({ $0.isPrivate == browser.privateView || $0.pin != nil }).count > 1
    }

    private var leading: CGFloat { sidebar ? corner : max(insets.leading, browser.controls, corner) }

    var body: some View {
        let fold = chrome.fold
        let open = 1 - fold
        VStack(spacing: 0) {
            if let tab = browser.active {
                Toolbar(browser: browser, tab: tab, sidebar: sidebar, fold: fold)
                    .frame(height: 36 + (Self.toolbar - 36) * open)
                    .padding(.leading, leading)
                    .padding(.trailing, insets.trailing)
                    .padding(.top, (clockColumn ? 14 : 4) * open)
                    .padding(.bottom, (strip ? 0 : clockColumn ? 22 : 6) * open)
            }
            if strip, let active = browser.active {
                // The clock and the signal occupy both rows on a Duo.
                TabStrip(browser: browser, active: active)
                    .frame(height: Self.strip)
                    .padding(.leading, insets.leading)
                    .padding(.trailing, insets.trailing)
                    .padding(.bottom, 6)
                    .opacity(Double(max(0, 1 - fold * 2)))
                    .frame(height: (Self.strip + 6) * open, alignment: .top)
                    .clipped()
                    .allowsHitTesting(fold < 0.5)
                    .accessibilityHidden(fold >= 0.5)
                    .transition(.opacity)
            }
        }
        .animation(Motion.settle, value: strip)
        .background {
            WindowControls(room: { _ in }) { room in
                if abs(room - corner) > 0.5 { corner = room }
            }
        }
        .ignoresSafeArea(.container, edges: .horizontal)
        .background {
            BarGround(tab: browser.active)
                .overlay(alignment: .bottom) { Palette.hairline.frame(height: 0.5) }
                .ignoresSafeArea()
        }
    }
}

/// Reserve the actual button widths first. Two equal flexible spacers can
/// give a 184-point group less than 100 points beside an open sidebar.
struct ToolbarFit {
    let extras: Bool
    let sidebarButton: Bool
    let addressWidth: CGFloat
    let offset: CGFloat

    init(width: CGFloat, sidebar: Bool) {
        // 42-point buttons, 8 between groups, 10 either side of the address.
        extras = width >= 184 + 134 + 20 + 160
        sidebarButton = !sidebar || width >= 134 + 84 + 20 + 160
        let left: CGFloat = 84 + (sidebarButton ? 50 : 0) + (extras ? 50 : 0)
        let right: CGFloat = 84 + (extras ? 50 : 0)
        addressWidth = max(0, min(380, width - left - right - 20))
        offset = max(0, left + 10 - (width - addressWidth) / 2)
    }
}

private struct Toolbar: View {
    @ObservedObject var browser: Browser
    @ObservedObject var tab: Tab
    let sidebar: Bool
    let fold: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let fit = ToolbarFit(width: width, sidebar: sidebar)
            ZStack {
                HStack(spacing: 8) {
                    if fit.sidebarButton {
                        round("sidebar.left", sidebar ? "Hide Sidebar" : "Show Sidebar") {
                            withAnimation(Motion.settle) { Prefs.shared.topSidebar.toggle() }
                        }
                    }
                    HStack(spacing: 0) {
                        button("chevron.left", "Back", enabled: tab.canGoBack) { tab.back() }
                        button("chevron.right", "Forward", enabled: tab.canGoForward) { tab.forward() }
                    }
                    .glass(Capsule(), interactive: true, else: Palette.ground)
                    if fit.extras {
                        round("book", "Bookmarks") { browser.showingBookmarks = true }
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 0) {
                        button("plus", browser.privateView ? "New private tab" : "New tab", holdForPrivate: true) {
                            browser.newTab(private: browser.privateView)
                        }
                        button("square.on.square", "Tabs") {
                            // Typing here, the keyboard would stay up over the cards.
                            if browser.editing { browser.dismiss() }
                            browser.showingTabs.toggle()
                        }
                        .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                            Feel.nudge()
                            withAnimation(Motion.settle) { browser.tabsMenu = true }
                        })
                    }
                    .glass(Capsule(), interactive: true, else: Palette.ground)
                    if fit.extras { round("gearshape", "Settings") { browser.settings = true } }
                }
                .opacity(Double(max(0, 1 - fold * 2)))
                .scaleEffect(1 - 0.08 * fold)
                .allowsHitTesting(fold < 0.5)
                .accessibilityHidden(fold >= 0.5)

                AddressBox(browser: browser, tab: tab, fold: fold)
                    .frame(width: fit.addressWidth - max(0, fit.addressWidth - 220) * fold)
                    .offset(x: fit.offset * (1 - fold))
            }
            .frame(width: width, height: proxy.size.height)
            .contentShape(Rectangle())
            .onTapGesture {
                if fold > 0 { browser.chrome.expand(over: tab) }
            }
        }
        .padding(.horizontal, 12)
    }

    private func round(_ symbol: String, _ title: LocalizedStringKey, enabled: Bool = true,
                       action: @escaping () -> Void) -> some View {
        button(symbol, title, enabled: enabled, action: action)
            .glass(Circle(), interactive: true, else: Palette.ground)
    }

    private func button(_ symbol: String, _ title: LocalizedStringKey, enabled: Bool = true,
                        holdForPrivate: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            Feel.tick()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.scaled(17, weight: .medium))
                .foregroundStyle(enabled ? Palette.ink : Palette.faint)
                .frame(width: 42, height: 42)
                .contentShape(Circle())
                .contentShape(.hoverEffect, Circle())
                .hoverEffect(.highlight)
        }
        .bareButton(holdForPrivate: holdForPrivate ? browser : nil)
        .disabled(!enabled)
        .accessibilityLabel(Text(title))
    }
}

/// Where you are, in the middle of the toolbar: the page's menu at its left,
/// the site in the middle, Reload (Stop while loading) at its right, and the
/// page's progress along its foot. A tap types a new address.
private struct AddressBox: View {
    @ObservedObject var browser: Browser
    @ObservedObject var tab: Tab

    let fold: CGFloat

    var body: some View {
        shown
            .opacity(browser.editing ? 0 : 1)
            .allowsHitTesting(!browser.editing)
            .accessibilityHidden(browser.editing)
            // Typed right here, as in Safari, not in a second field below.
            // Always there, hidden: it takes the caret when typing starts.
            .overlay {
                AddressField(browser: browser)
                    .opacity(browser.editing ? 1 : 0)
                    .allowsHitTesting(browser.editing)
                    .accessibilityHidden(!browser.editing)
            }
            .glass(Capsule(), interactive: true, solid: 0.6, else: Palette.ground)
            .overlay(alignment: .bottom) {
                if tab.loading, tab.progress > 0, tab.progress < 1 {
                    GeometryReader { proxy in
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(width: proxy.size.width * tab.progress, height: 2)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .animation(.easeOut(duration: 0.2), value: tab.progress)
                    }
                    .padding(.horizontal, 14)
                    .allowsHitTesting(false)
                }
            }
    }

    private var shown: some View {
        HStack(spacing: 4) {
            Button {
                Feel.tick()
                withAnimation(Motion.settle) { browser.holding = true }
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.scaled(15, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .frame(width: 38 * (1 - fold), height: 36 - 10 * fold)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Page menu")
            .disabled(tab.isBlank || fold >= 0.5)
            .opacity((tab.isBlank ? 0.35 : 1) * max(0, 1 - Double(fold) * 2))
            .accessibilityHidden(fold >= 0.5)

            HStack(spacing: 5) {
                if !tab.isBlank, tab.address?.scheme == "https" {
                    Image(systemName: "lock.fill")
                        .font(.scaled(10))
                        .foregroundStyle(Palette.muted)
                }
                Text(tab.isBlank ? String(localized: "Search or enter an address") : tab.short)
                    .font(.scaled(15 - 2.5 * fold, weight: tab.isBlank ? .regular : .medium))
                    .foregroundStyle(tab.isBlank ? Palette.muted : Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                Feel.tick()
                if fold > 0.5 { browser.chrome.expand(over: tab) }
                else { withAnimation(Motion.quick) { browser.edit() } }
            }

            Button {
                Feel.tick()
                if tab.loading { tab.stop() } else { tab.reload() }
            } label: {
                Image(systemName: tab.loading ? "xmark" : "arrow.clockwise")
                    .font(.scaled(14, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .frame(width: 38 * (1 - fold), height: 36 - 10 * fold)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tab.loading ? "Stop" : "Reload")
            .disabled(tab.isBlank || fold >= 0.5)
            .opacity(tab.isBlank ? 0 : max(0, 1 - Double(fold) * 2))
            .accessibilityHidden(fold >= 0.5)
        }
        .padding(.horizontal, 10 * fold)
        .frame(height: 42 - 14 * fold)
    }
}

/// The open tabs, one strip each, sharing the row as Safari's do: wide while
/// they fit, scrolling sideways at a strip's narrowest. Pinned tabs first, as
/// their icon alone. The one in front stands out and has its ✕.
private struct TabStrip: View {
    @ObservedObject var browser: Browser
    @ObservedObject var active: Tab
    @Environment(\.colorScheme) private var scheme
    static let narrowest: CGFloat = 132

    private var pageScheme: ColorScheme {
        guard !active.isBlank, active.failure == nil else { return scheme }
        return StatusBar.pageScheme(active.behindClock, scheme: scheme == .dark ? .dark : .light) ?? scheme
    }

    private var pinned: [Tab] { browser.tabs.filter { $0.pin != nil } }
    private var loose: [Tab] { browser.tabs.filter { $0.pin == nil && $0.isPrivate == browser.privateView } }

    var body: some View {
        GeometryReader { proxy in
            let spacing: CGFloat = 4
            let pinWidth: CGFloat = 44
            let room = proxy.size.width - 20 - CGFloat(pinned.count) * (pinWidth + spacing)
            let count = CGFloat(max(1, loose.count))
            let width = max(Self.narrowest, (room - spacing * (count - 1)) / count)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: spacing) {
                        ForEach(pinned) { tab in
                            Chip(browser: browser, tab: tab, compact: true)
                                .frame(width: pinWidth)
                                .id(tab.id)
                        }
                        ForEach(loose) { tab in
                            Chip(browser: browser, tab: tab, compact: false)
                                .frame(width: width)
                                .id(tab.id)
                                .transition(.opacity.combined(with: .scale(0.9)))
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: proxy.size.height)
                    .animation(Motion.settle, value: loose.map(\.id))
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: browser.activeID, initial: true) { _, id in
                    guard let id else { return }
                    withAnimation(Motion.settle) { reader.scrollTo(id, anchor: .center) }
                }
            }
            .environment(\.colorScheme, pageScheme)
        }
    }
}

private struct Chip: View {
    @ObservedObject var browser: Browser
    @ObservedObject var tab: Tab
    let compact: Bool

    private var live: Bool { tab.id == browser.activeID }

    var body: some View {
        HStack(spacing: 7) {
            if compact {
                Mark(icon: tab.icon, letter: tab.pin ?? tab.letter, size: 18)
                    .frame(maxWidth: .infinity)
            } else {
                if live {
                    closeButton
                } else if !tab.isBlank {
                    Mark(icon: tab.icon, letter: tab.letter, size: 16)
                }
                Text(browser.locked && tab.isPrivate ? String(localized: "Private tab") : tab.label)
                    .font(.scaled(13, weight: live ? .semibold : .regular))
                    .foregroundStyle(live ? Palette.ink : Palette.muted)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: live ? .center : .leading)
                if live, !tab.isBlank {
                    Mark(icon: tab.icon, letter: tab.letter, size: 16).opacity(0)
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(maxHeight: .infinity)
        .background {
            // Over whatever colour the page gives the bar: a shade of the
            // ink, darker for the tab in front, as Safari's strip reads.
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Palette.ink.opacity(live ? 0.13 : 0.05))
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture {
            guard !live else { return }
            Feel.tick()
            withAnimation(Motion.glide) { browser.pickBeside(tab) }
        }
        .contextMenu {
            Button {
                withAnimation(Motion.settle) { browser.pin(tab) }
            } label: { Label(tab.pin == nil ? "Pin" : "Unpin", systemImage: tab.pin == nil ? "pin" : "pin.slash") }
            if let url = tab.address, !tab.isPrivate {
                Button { UIPasteboard.general.url = url } label: { Label("Copy Link", systemImage: "link") }
                Button { browser.share(tab) } label: { Label("Share", systemImage: "square.and.arrow.up") }
            }
            Button(role: .destructive) {
                withAnimation(Motion.settle) { browser.close(tab) }
            } label: { Label("Close Tab", systemImage: "xmark") }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(live ? [.isButton, .isSelected] : .isButton)
    }

    private var closeButton: some View {
        Button {
            Feel.tick()
            withAnimation(Motion.settle) { browser.close(tab) }
        } label: {
            Image(systemName: "xmark")
                .font(.scaled(10, weight: .bold))
                .foregroundStyle(Palette.muted)
                .frame(width: 20, height: 20)
                .background(Palette.hover, in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close Tab")
    }
}

/// Under the bar, as under Safari's: the colour at the top of the page, so the
/// page reads as running up behind its bar; the app's ground on a new tab.
private struct BarGround: View {
    var tab: Tab?

    var body: some View {
        if let tab { Watched(tab: tab) } else { Palette.backdrop }
    }

    private struct Watched: View {
        @ObservedObject var tab: Tab
        var body: some View {
            (tab.isBlank || tab.failure != nil ? nil : tab.behindClock).map { Color(uiColor: $0) } ?? Palette.backdrop
        }
    }
}
