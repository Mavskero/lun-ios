import SwiftUI
import UIKit
import WebKit

// Lun's steps for the Android-style Back (EdgeBack.swift), and the swipe
// that opens the wide layout's sidebar from the middle of the page.

extension Browser {
    /// Called once, from the shell, when the window is there.
    func armBack() {
        EdgeBackRoot.field = { [weak self] in
            guard let self, self.editing else { return nil }
            return { [weak self] in withAnimation(Motion.settle) { self?.dismiss() } }
        }
        EdgeBackRoot.browserStep = { [weak self] point in self?.backStep(at: point) }
        SidebarSwipe.browser = self
    }

    /// What one swipe back does at `point`, in Android's order, or nil when
    /// there is nothing left to go back to.
    func backStep(at point: CGPoint) -> (() -> Void)? {
        if holding { return { [weak self] in withAnimation(Motion.settle) { self?.holding = false } } }
        if tabsMenu { return { [weak self] in withAnimation(Motion.settle) { self?.tabsMenu = false } } }
        if finding, let tab = active {
            return { tab.web.findInteraction?.dismissFindNavigator() }
        }
        if zapping != nil { return { [weak self] in withAnimation(Motion.settle) { self?.stopZap() } } }
        if peek != nil { return { [weak self] in self?.dropPeek() } }
        if showingTabs { return { [weak self] in self?.showingTabs = false } }
        // The wide layout's sidebar, when the swipe starts in it.
        if topBar, Prefs.shared.topSidebar, point.x < Sidebar.width + 20 {
            return { withAnimation(Motion.settle) { Prefs.shared.topSidebar = false } }
        }
        guard let tab = active else { return nil }
        if tab.reading { return { [weak self] in self?.read(tab) } }
        if let back = tab.pageBackStep() { return back }
        // Opened by another tab's page, and at its first page: closed, back
        // to the tab that opened it, as Chrome on Android does.
        if let opener = tab.opener, let parent = tabs.first(where: { $0.id == opener }) {
            return { [weak self] in
                guard let self else { return }
                withAnimation(Motion.settle) {
                    self.close(tab)
                    if self.activeID != parent.id { self.select(parent) }
                }
            }
        }
        return nil
    }
}

extension Tab {
    /// A swipe that starts during a load is Stop, even if WebKit finishes
    /// before the finger lifts. Only the next swipe may navigate or close.
    func pageBackStep() -> (() -> Void)? {
        let stopping = web.isLoading
        guard stopping || web.canGoBack else { return nil }
        return { [weak self] in
            guard let self else { return }
            if web.isLoading { stop() }
            else if !stopping { back() }
        }
    }
}

/// On the wide layout: a swipe right that starts in the middle of the page
/// (not at an edge, which is Back) opens the sidebar; with it open, a swipe
/// left puts it away. A page zoomed in, that can still scroll sideways, keeps
/// its swipe.
final class SidebarSwipe: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
    @MainActor static weak var browser: Browser?

    @MainActor static func install(on window: UIWindow) {
        guard window.gestureRecognizers?.contains(where: { $0 is SidebarSwipe }) != true else { return }
        window.addGestureRecognizer(SidebarSwipe())
    }

    private var opening = true
    private var done = false

    init() {
        super.init(target: nil, action: nil)
        delegate = self
        maximumNumberOfTouches = 1
        addTarget(self, action: #selector(moved))
    }

    @MainActor private var browser: Browser? { Self.browser }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        MainActor.assumeIsolated {
            guard let browser, browser.topBar, browser.roomy, let window = view as? UIWindow,
                  window.rootViewController?.presentedViewController == nil,
                  !browser.editing, !browser.showingTabs, !browser.holding, !browser.tabsMenu,
                  !browser.finding, browser.zapping == nil, browser.peek == nil
            else { return false }
            let start = location(in: window)
            let width = window.bounds.width
            // The edges are Back's.
            let screen = EdgeBackScreen.of(window)
            let left = EdgeBackPreferences.enabled ? EdgeBackPreferences.width(screen, .left) : 0
            let right = EdgeBackPreferences.enabled ? EdgeBackPreferences.width(screen, .right) : 0
            guard start.x > left + 4, start.x < width - right - 4 else { return false }
            // On the page itself: the row of tabs scrolls sideways, and the
            // sidebar's rows swipe.
            guard let web = browser.active?.web, web.window === window,
                  VideoSeek.shared.session?.web !== web,
                  web.convert(web.bounds, to: window).contains(start) else { return false }
            let move = translation(in: window)
            guard abs(move.x) > 1.75 * abs(move.y) else { return false }
            let open = Prefs.shared.topSidebar
            if !open {
                guard move.x > 0 else { return false }
                // A page that can still scroll back sideways scrolls.
                if let scroll = browser.active?.web.scrollView,
                   scroll.contentOffset.x > -scroll.adjustedContentInset.left + 1 { return false }
            } else {
                guard move.x < 0 else { return false }
            }
            opening = !open
            done = false
            return true
        }
    }

    @objc private func moved() {
        MainActor.assumeIsolated {
            guard let window = view else { return }
            let distance = translation(in: window).x * (opening ? 1 : -1)
            let speed = velocity(in: window).x * (opening ? 1 : -1)
            switch state {
            case .changed:
                if !done, distance > 70 { toggle() }
            case .ended:
                if !done, distance > 24, speed > 400 { toggle() }
            default:
                break
            }
        }
    }

    @MainActor private func toggle() {
        done = true
        if EdgeBackPreferences.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        let open = opening
        withAnimation(Motion.settle) { Prefs.shared.topSidebar = open }
    }

    /// The page's own scrolling waits for this to give up, which it does at
    /// once for anything that isn't a sideways swipe on the wide layout.
    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        MainActor.assumeIsolated {
            guard let browser, browser.topBar, let web = browser.active?.web,
                  let otherView = other.view, otherView.isDescendant(of: web) else { return false }
            return other is UIPanGestureRecognizer
        }
    }
}

/// Settings › Back gesture: the same controls every Mavskero fork has
/// (docs/android-back-gesture.md in sidestore-source).
struct BackGestureSection: View {
    @AppStorage(EdgeBackPreferences.enabledKey) private var enabled = true
    @AppStorage(EdgeBackPreferences.widthKey(.outer, .left))
    private var outerLeft = EdgeBackPreferences.defaultWidth(.outer, .left)
    @AppStorage(EdgeBackPreferences.widthKey(.outer, .right))
    private var outerRight = EdgeBackPreferences.defaultWidth(.outer, .right)
    @AppStorage(EdgeBackPreferences.widthKey(.inner, .left))
    private var innerLeft = EdgeBackPreferences.defaultWidth(.inner, .left)
    @AppStorage(EdgeBackPreferences.widthKey(.inner, .right))
    private var innerRight = EdgeBackPreferences.defaultWidth(.inner, .right)
    @AppStorage(EdgeBackPreferences.hapticsKey) private var haptics = true
    @AppStorage(EdgeBackPreferences.triggerKey) private var trigger = EdgeBackPreferences.defaultTrigger
    @AppStorage(EdgeBackPreferences.sidesKey) private var sides = EdgeBackSides.both.rawValue

    private func width(_ screen: EdgeBackScreen, _ side: EdgeBackSide) -> Binding<Double> {
        switch (screen, side) {
        case (.outer, .left): $outerLeft
        case (.outer, .right): $outerRight
        case (.inner, .left): $innerLeft
        case (.inner, .right): $innerRight
        }
    }

    var body: some View {
        Section {
            Toggle("Swipe from the edge to go back", isOn: $enabled).tint(.green)
            if enabled {
                Picker("Edges", selection: $sides) {
                    ForEach(EdgeBackSides.allCases) { Text($0.title).tag($0.rawValue) }
                }
                ForEach(EdgeBackScreen.allCases) { screen in
                    ForEach(EdgeBackSide.allCases) { side in
                        if side == .left ? sides != EdgeBackSides.right.rawValue : sides != EdgeBackSides.left.rawValue {
                            EdgeWidthSlider(screen: screen, side: side, value: width(screen, side),
                                            range: EdgeBackPreferences.widths)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Trigger distance")
                        Spacer(minLength: 8)
                        Text("\(Int(trigger.rounded())) pt")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $trigger, in: EdgeBackPreferences.triggers, step: 1)
                        .accessibilityLabel(Text("Trigger distance"))
                        .accessibilityValue("\(Int(trigger.rounded())) pt")
                }
                Toggle("Haptic when it will go back", isOn: $haptics).tint(.green)
                Button("Restore Default Widths and Distance") {
                    EdgeBackPreferences.resetWidths()
                    outerLeft = EdgeBackPreferences.defaultWidth(.outer, .left)
                    outerRight = EdgeBackPreferences.defaultWidth(.outer, .right)
                    innerLeft = EdgeBackPreferences.defaultWidth(.inner, .left)
                    innerRight = EdgeBackPreferences.defaultWidth(.inner, .right)
                    trigger = EdgeBackPreferences.defaultTrigger
                }
            }
        } header: {
            Text("Back gesture")
        } footer: {
            Text("Swipe in from the left or right edge of the screen to put the keyboard away, close a sheet, a menu or the sidebar, go back a page, or close a tab a page opened and return to the one that opened it. While a page is loading, swipe once to stop loading and again to go back. With nowhere left to go, one more swipe within 3 seconds leaves Lun. Widths are set per edge and per screen (the inner screen is the open Duo's, and iPad's). The inner screen's left edge starts 40% wider for a case's rim. While a slider moves, the edge shows the strip. The trigger distance is how far in a swipe goes before letting go goes back.")
        }
    }
}
