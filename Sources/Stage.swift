import SwiftUI
import WebKit

/// The one place a page is allowed to be. Tabs hand their web view over when
/// they become the live one and get it back untouched — no reload, no lost
/// scroll position.
///
/// The page runs under the status bar and under the pill; a band the page's
/// own colour sits behind the clock so the time stays readable.
struct Page: View {
    @ObservedObject var tab: Tab
    /// The status bar's height: the page ignores the safe area, so it is told.
    var top: CGFloat
    /// Something of the app's is over the top of the page (the sheet, the
    /// field): the clock goes back to the app's own colour.
    var covered = false
    /// Which safe area edges the page runs under: not the sides beside a
    /// Duo's rail, which keeps its own band.
    var edges: Edge.Set = .all
    var keyboardAccessory: CGFloat = 0
    @Environment(\.colorScheme) private var scheme

    /// What sits behind the clock: the page's theme-color, else its own
    /// background; nothing while a blank tab or an error page shows.
    private var behindClock: UIColor? {
        guard !covered, !tab.isBlank, tab.failure == nil else { return nil }
        // Beside a Duo's rail the clock sits on the rail, not on the page.
        return edges == .all ? tab.behindClock : tab.railColour
    }

    private var statusKey: String {
        "\(behindClock.map { "\($0)" } ?? "none")|\(scheme == .dark)"
    }

    var body: some View {
        ZStack(alignment: .top) {
            WebStage(tab: tab.isBlank ? nil : tab, keyboardAccessory: keyboardAccessory)
                // On the outer screen RailBand draws the whole background.
                .background {
                    if !tab.isBlank { Palette.ground }
                    else if edges == .all { HomeBackground() }
                }
                .overlay {
                    if tab.duskPending {
                        Color(uiColor: Dusk.underPage).transition(.identity)
                    }
                }
                .ignoresSafeArea(edges: edges)
            Band(tint: tab.isBlank || tab.failure != nil ? nil : tab.behindClock, height: top)
        }
        .overlay {
            if let failure = tab.failure { Failed(tab: tab, failure: failure) }
        }
        .overlay(alignment: .top) {
            // Pull to refresh, said: an arrow that turns as the page is
            // pulled, and stands when letting go will reload.
            if tab.pull > 0 {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .rotationEffect(.degrees(Double(tab.pull) * 270))
                    .frame(width: 36, height: 36)
                    .glass(Circle(), else: Palette.wash)
                    .opacity(Double(min(1, tab.pull * 1.5)))
                    .scaleEffect(tab.pull >= 1 ? 1.1 : 0.8 + 0.2 * tab.pull)
                    .padding(.top, top + 10)
                    .animation(Motion.quick, value: tab.pull >= 1)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if tab.waking {
                // Laid exactly where the page is: beside a Duo's rail the
                // page stops at the rail, and a card running under it fitted
                // the picture narrower, off to one side, and the page jumped
                // into place when it came in (the cold launch "in pieces").
                Card(tab: tab, top: top, edges: edges, strict: true)
                    .allowsHitTesting(false)
                    .transition(.identity)
            }
        }
        .onChange(of: statusKey, initial: true) { _, _ in
            StatusBar.follow(behindClock, scheme: scheme == .dark ? .dark : .light)
        }
        .onDisappear { StatusBar.follow(nil, scheme: scheme == .dark ? .dark : .light) }
    }
}

/// What a page looked like when it was last on screen: for walking past it,
/// and for a tab that hasn't been shown since launch.
struct Card: View {
    var tab: Tab?
    var top: CGFloat
    var edges: Edge.Set = .all
    /// Over the live page: the picture only when it is the page's own shape.
    /// One taken on the other screen, or the other way up, would only sit
    /// beside where the page will be; the plain ground hands over cleaner.
    var strict = false

    var body: some View {
        ZStack {
            if strict, let paper = tab?.wakeGround { Color(uiColor: paper) } else { Palette.ground }
            if strict, let image = tab?.snapshot {
                GeometryReader { proxy in
                    if Card.fits(image.size, proxy.size) {
                        Image(uiImage: image)
                            .resizable()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                }
            } else if let image = tab?.snapshot {
                // Laid over the ground, not beside it: a picture never gets
                // to decide how big the card is. The picture is the whole
                // screen, so filling it scales it evenly and crops nothing.
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else if !strict {
                Text(tab?.label ?? String(localized: "New tab"))
                    .font(.scaled(15))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .padding(.horizontal, 40)
            }
        }
        .clipped()
        .ignoresSafeArea(edges: edges)

    }

    static func fits(_ picture: CGSize, _ frame: CGSize) -> Bool {
        guard picture.width > 0, picture.height > 0, frame.width > 0, frame.height > 0 else { return false }
        let ratio = (picture.width / picture.height) / (frame.width / frame.height)
        return abs(ratio - 1) < 0.02
    }
}

/// Behind the status bar: the page's own colour, so the page reads as
/// running up to the top edge. Where the clock wouldn't read on it (a white
/// page in dark mode, a black one in light), a soft fade of the app's ground
/// under the clock instead of a hard band.
struct Band: View {
    var tint: UIColor?
    var height: CGFloat

    var body: some View {
        // As in Safari: the colour of what's at the top of the page, carried
        // up behind the clock, so the page's bar reads as running to the
        // edge; the clock's text turns light or dark to read on it.
        (tint.map { Color(uiColor: $0) } ?? Color.clear)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .animation(.easeOut(duration: 0.2), value: tint)
            .allowsHitTesting(false)
    }
}

struct WebStage: UIViewRepresentable {
    let tab: Tab?
    let keyboardAccessory: CGFloat

    func makeUIView(context: Context) -> StageView { StageView() }

    func updateUIView(_ view: StageView, context: Context) {
        view.accessory = keyboardAccessory
        view.show(tab)
    }

    static func dismantleUIView(_ view: StageView, coordinator: ()) { view.show(nil) }
}

final class StageView: UIView {
    private weak var current: Tab?
    private var keyboard = CGRect.null
    private var lastTouch: (y: CGFloat, time: TimeInterval)?
    private var footerHeight: CGFloat?
    private weak var movingPage: UIView?
    private var fullscreen: NSKeyValueObservation?
    var accessory: CGFloat = 0 {
        didSet { if oldValue != accessory { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        for event in [UIResponder.keyboardWillShowNotification, UIResponder.keyboardWillChangeFrameNotification,
                      UIResponder.keyboardWillHideNotification, UIResponder.keyboardDidHideNotification,
                      UIResponder.keyboardDidChangeFrameNotification, UIResponder.keyboardDidShowNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged), name: event, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // SwiftUI can forward the initial hit test without a UIEvent.
        if bounds.contains(point) { lastTouch = (point.y, CACurrentMediaTime()) }
        return super.hitTest(point, with: event)
    }

    /// Work in the live page's coordinates. A detached keyboard, the
    /// address field and other sheets must not shrink the page behind them.
    static func visibleHeight(in bounds: CGRect, keyboard: CGRect) -> CGFloat {
        let covered = bounds.intersection(keyboard)
        guard !covered.isNull, covered.maxY >= bounds.maxY - 1,
              covered.width >= bounds.width * 0.95, covered.minY > bounds.minY else { return bounds.height }
        return covered.minY - bounds.minY
    }

    @objc private func keyboardChanged(_ note: Notification) {
        guard let tab = current, let window else { return }
        let info = note.userInfo
        let end = (info?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .null
        let hiding = note.name == UIResponder.keyboardWillHideNotification || note.name == UIResponder.keyboardDidHideNotification
        let visible = !hiding && end.intersects(window.screen.bounds) && tab.web.firstResponderTextInput()
        let frame = visible ? end : .null
        guard keyboard != frame else { return }
        keyboard = frame
        let duration = info?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0
        let curve = info?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? 0
        let options: UIView.AnimationOptions = [.beginFromCurrentState, .allowUserInteraction, .init(rawValue: curve << 16)]
        let full = viewport
        let next = pageFrame(in: full)
        let raised = next.height < full.height
        let before = tab.web.frame.height - (tab.aboveKeyboard ? 0 : tab.toolbarHeight)
        let after = next.height - (raised ? 0 : tab.toolbarHeight)
        if !tab.aboveKeyboard, raised {
            footerHeight = lastTouch.flatMap { touch in
                let distance = before - touch.y
                guard CACurrentMediaTime() - touch.time < 2, touch.y > after,
                      (0...90).contains(distance) else { return nil }
                return min(132, max(88, distance * 2 + 12))
            }
            lastTouch = nil
        }
        // A bottom input can move twice as WebKit first scrolls to the
        // caret and then lays out a fixed footer. Carry the visible page
        // along the keyboard curve while the real view settles underneath.
        // This short-lived image never becomes a tab card or goes to disk.
        movingPage?.removeFromSuperview()
        var transition: (cover: UIView, page: UIView)?
        if let footerHeight, raised != tab.aboveKeyboard, duration > 0, !UIAccessibility.isReduceMotionEnabled,
           before > 0, after > 0, tab.web.isOpaque, !tab.waking, let image = tab.now(keepForCard: false) {
            UIView.performWithoutAnimation {
                transition = self.transitionPage(image, height: before, footer: footerHeight, background: tab.unpainted)
            }
        }
        if !raised { footerHeight = nil }
        UIView.animate(withDuration: duration, delay: 0, options: options) {
            self.layoutPage()
            transition?.page.frame.size.height = after
        } completion: { _ in
            guard let cover = transition?.cover else { return }
            UIView.animate(withDuration: 0.1, animations: { cover.alpha = 0 }) { _ in cover.removeFromSuperview() }
        }
    }

    /// Keep the document anchored while the area around the bottom field
    /// follows the keyboard. The real web view continues to accept input.
    private func transitionPage(_ image: UIImage, height: CGFloat, footer: CGFloat, background: UIColor) -> (UIView, UIView)? {
        let fieldHeight = min(footer, height)
        let area = CGRect(x: 0, y: height - fieldHeight, width: bounds.width, height: fieldHeight)
        let pixels = area.applying(CGAffineTransform(scaleX: image.scale, y: image.scale))
        guard let crop = image.cgImage?.cropping(to: pixels) else { return nil }
        let cover = UIView(frame: bounds)
        cover.isUserInteractionEnabled = false
        cover.clipsToBounds = true
        cover.backgroundColor = background
        let page = UIView(frame: CGRect(x: 0, y: 0, width: bounds.width, height: height))
        page.clipsToBounds = true
        let body = UIImageView(image: image)
        body.contentMode = .top
        body.clipsToBounds = true
        body.frame.size.height = height - fieldHeight
        page.addSubview(body)
        let field = UIImageView(image: UIImage(cgImage: crop, scale: image.scale, orientation: .up))
        field.frame = area
        field.autoresizingMask = .flexibleTopMargin
        page.addSubview(field)
        cover.addSubview(page)
        addSubview(cover)
        movingPage = cover
        return (cover, page)
    }

    // A fold after dismissing the keyboard can leave the hosting view
    // taller than its window. Fixed footers must stay inside the window.
    static func viewport(in bounds: CGRect, window: CGRect) -> CGRect {
        guard window.maxY > bounds.minY else { return bounds }
        var rect = bounds
        rect.size.height = min(bounds.maxY, window.maxY) - bounds.minY
        return rect
    }

    private var viewport: CGRect {
        guard let window else { return bounds }
        return Self.viewport(in: bounds, window: convert(window.bounds, from: window))
    }

    private func pageFrame(in bounds: CGRect) -> CGRect {
        var frame = bounds
        if let window, !keyboard.isNull {
            let local = convert(keyboard, from: window.screen.coordinateSpace)
            frame.size.height = Self.visibleHeight(in: bounds, keyboard: local)
        }
        if frame.height < bounds.height {
            frame.size.height -= min(accessory, max(0, frame.height - 96))
        }
        return frame
    }

    private func layoutPage() {
        guard let tab = current, tab.web.superview === self else { return }
        let full = viewport
        let frame = pageFrame(in: full)
        let raised = frame.height < full.height
        if raised, !tab.aboveKeyboard { tab.aboveKeyboard = true }
        if tab.web.frame != frame { tab.web.frame = frame }
        if !raised, tab.aboveKeyboard { tab.aboveKeyboard = false }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // In full screen WebKit has the page in a window of its own, which
        // went black when a layout here took it back.
        if Self.away(current) { return }
        if let web = current?.web, web.superview !== self, window != nil {
            addSubview(web)
        }
        layoutPage()
    }

    private static func away(_ tab: Tab?) -> Bool {
        guard let web = tab?.web else { return false }
        return web.fullscreenState != .notInFullscreen
    }

    func show(_ tab: Tab?) {
        if tab != nil, current === tab, Self.away(tab) { return }
        // Not "is it the same view" but "is it here": a web view can have only
        // one superview, and another stage asking for it takes it away.
        if current === tab, tab == nil || tab?.web.superview === self { return }
        if current?.web.superview === self {
            current?.aboveKeyboard = false
            current?.web.removeFromSuperview()
        }
        lastTouch = nil
        footerHeight = nil
        movingPage?.removeFromSuperview()
        keyboard = .null
        current = tab
        // Out of full screen, the page may have come back at an old size, or
        // to a stage no longer shown (a Duo folded meanwhile).
        fullscreen = tab?.web.observe(\.fullscreenState) { [weak self] web, _ in
            MainActor.assumeIsolated {
                if web.fullscreenState == .notInFullscreen { self?.setNeedsLayout() }
            }
        }
        guard let page = tab?.web, !Self.away(tab) else { return }
        page.removeFromSuperview()
        page.frame = viewport
        addSubview(page)
        setNeedsLayout()
    }
}

/// The page as it was the instant it started to move, exactly as it was on
/// screen: its picture, and the band behind the clock over it, at the size
/// they had, so the two shrink and slide as one thing and nothing appears or
/// goes when the motion ends.
struct Still: View {
    let image: UIImage?
    var tint: UIColor?
    var top: CGFloat
    /// How much of the band still shows: none once the page has shrunk
    /// away from the clock, where it has nothing left to do.
    var band: CGFloat = 1

    var body: some View {
        ZStack(alignment: .top) {
            Palette.ground
            if let image {
                // The screen's own width, the picture's own proportions,
                // from the top: never filled into a frame of another shape,
                // which scaled it up and cropped it.
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            // The band the live page has behind the clock, part of the card:
            // it shrinks and slides with the page and is there when the live
            // page takes over again, so nothing pops in at the end.
            // The fade the live page has under the clock, only while the
            // card still sits where the page does.
            if band > 0.01 {
                Band(tint: tint, height: top)
                    .opacity(Double(band))
            }
        }
    }
}

/// A blur that grows toward the bottom edge, from nothing to its strongest at
/// the very edge, with no tint of its own: the page shows through, only
/// softer. UIKit has no public variable blur, so it is built from a few
/// plain blurs of rising strength, each held part-way through its animation
/// (the radius is what changes along the way; at these fractions the
/// material's tint stays out of it) and each masked to a band that overlaps
/// the next. With Reduce Transparency on, nothing: the page as it is.
/// The blur under the pill, as tall as what the pill covers: the full foot
/// open, the folded one folded, in step with the fold between.
struct FootFade<Blur: View>: View {
    @ObservedObject var chrome: Chrome
    let safeBottom: CGFloat
    @ViewBuilder let blur: () -> Blur

    var body: some View {
        let foot = Metrics.foot(safeBottom)
        let least = Metrics.footFolded(safeBottom)
        blur().frame(height: foot - (foot - least) * chrome.fold)
    }
}

struct Fade: UIViewRepresentable {
    /// The page's own darkness, when it's known: a dark page under a light
    /// iPhone fades into a dark blur, not a pale band (and the other way).
    var dark: Bool? = nil
    func makeUIView(context: Context) -> FadeView { FadeView() }
    func updateUIView(_ view: FadeView, context: Context) {
        let style: UIUserInterfaceStyle = dark.map { $0 ? .dark : .light } ?? .unspecified
        if view.overrideUserInterfaceStyle != style { view.overrideUserInterfaceStyle = style }
    }
}

/// The fade under the pill, following the page in front: its top colour
/// says whether it is a dark page (the bottom is rarely read on its own).
struct PageFade: View {
    @ObservedObject var tab: Tab
    var body: some View {
        Fade(dark: tab.edge.map { colour in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard colour.getRed(&r, green: &g, blue: &b, alpha: &a), a > 0.5 else { return nil }
            return 0.2126 * r + 0.7152 * g + 0.0722 * b < 0.4
        } ?? nil)
    }
}

final class FadeView: UIView {
    /// How far along each layer's blur is held, and where its band starts
    /// (0 the top of the fade, 1 the bottom edge).
    private static let steps: [(strength: CGFloat, from: CGFloat)] = [
        // Light: the page under the pill is still the page, readable and
        // tappable, only softened toward the edge.
        (0.03, 0.0), (0.06, 0.35), (0.11, 0.6), (0.18, 0.85),
    ]

    private var layers: [(view: UIVisualEffectView, mask: Gradient)] = []
    private var animators: [UIViewPropertyAnimator] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        for step in Self.steps {
            let view = UIVisualEffectView(effect: nil)
            // A mask view, not a mask layer: a visual effect view drops its
            // blur under a layer mask.
            let mask = Gradient()
            let gradient = mask.layer as! CAGradientLayer
            gradient.startPoint = CGPoint(x: 0.5, y: 0)
            gradient.endPoint = CGPoint(x: 0.5, y: 1)
            gradient.colors = [UIColor.clear.cgColor, UIColor.black.cgColor]
            // Each band fades in over the step above it, so no edge shows.
            let start = max(0, step.from - 0.25)
            gradient.locations = [NSNumber(value: Double(start)), NSNumber(value: Double(min(1, step.from + 0.15)))]
            view.mask = mask
            addSubview(view)
            layers.append((view, mask))
        }
        hold()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(hold), name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        // An animator held part-way loses its place when the app comes back.
        center.addObserver(self, selector: #selector(hold), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The blurs are held part-way with the look they were made in: made
    /// again when the look changes.
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.userInterfaceStyle != previous?.userInterfaceStyle { hold() }
    }

    @objc private func hold() {
        animators.forEach { $0.stopAnimation(true) }
        animators = []
        let solid = UIAccessibility.isReduceTransparencyEnabled
        for (index, layer) in layers.enumerated() {
            layer.view.effect = nil
            layer.view.isHidden = solid
            guard !solid else { continue }
            let animator = UIViewPropertyAnimator(duration: 1, curve: .linear) {
                layer.view.effect = UIBlurEffect(style: .regular)
            }
            animator.pausesOnCompletion = true
            animator.fractionComplete = Self.steps[index].strength
            animators.append(animator)
        }
    }

    /// Held blurs set up before the view is in a window don't take: they are
    /// set up again once it is.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { hold() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in layers {
            layer.view.frame = bounds
            layer.mask.frame = layer.view.bounds
        }
        CATransaction.commit()
    }

    deinit {
        animators.forEach { $0.stopAnimation(true) }
    }

    final class Gradient: UIView {
        override class var layerClass: AnyClass { CAGradientLayer.self }
    }
}

/// Where a page couldn't be opened: what happened, and Try Again.
struct Failed: View {
    @ObservedObject var tab: Tab
    let failure: Tab.Failure

    var body: some View {
        ZStack {
            Palette.ground.ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.scaled(26, weight: .medium))
                    .foregroundStyle(Palette.muted)
                Text("Can't open this page")
                    .font(.scaled(19, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text(failure.reason)
                    .font(.scaled(15))
                    .foregroundStyle(Palette.muted)
                    .multilineTextAlignment(.center)
                Text(Address.pretty(failure.url))
                    .font(.scaled(13))
                    .foregroundStyle(Palette.faint)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button {
                    Feel.tick()
                    tab.failure = nil
                    tab.go(to: failure.url)
                } label: {
                    Text("Try Again")
                        .font(.scaled(15, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, 24)
                        .frame(height: 44)
                        .glass(Capsule(), interactive: true, else: Palette.wash)
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
            }
            .padding(.horizontal, 40)
        }
    }
}

/// The page between full screen and its card: as wide as the screen and
/// cut from the top to the card's shape, then scaled and moved onto the
/// card, its corners rounding as it goes. At 0 it is the page; at 1 it is
/// the card's picture, to the point.
struct Zoom: View, Animatable {
    let image: UIImage?
    var tint: UIColor?
    var top: CGFloat
    /// Animated as one number, so every part of it (size, crop, corners,
    /// place) moves together on the same curve, never apart.
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    let screen: CGSize
    /// Where the page starts across: past the Duo's rail when it is on the
    /// left.
    var x0: CGFloat = 0
    let target: CGRect
    /// Whose page it is: its name comes down under it, to where it sits
    /// under the card.
    var tab: Tab?
    /// Large cards wear their name over them, left-aligned.
    var nameAbove = false
    var visible: Bool
    var returning: Bool

    var body: some View {
        let p = max(0, min(1, progress))
        let end = target.width / max(1, screen.width)
        let scale = 1 + (end - 1) * p
        // The card's height, at the screen's width.
        let cut = target.height / max(0.01, end)
        let height = screen.height + (cut - screen.height) * p
        let radius = (18 * p) / max(0.01, scale)
        // On the same screen wait for the text to line up before handing
        // over. A preview from the other display has a different layout.
        let handover: CGFloat = Card.fits(image?.size ?? .zero, screen) ? 0.004 : 0.15
        ZStack(alignment: .top) {
            Palette.ground
            if let image, image.size.width > 0 {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: screen.width, height: screen.width * image.size.height / image.size.width)
            } else if visible, let tab {
                // A first visit may have no saved page yet. Carry exactly
                // the same icon as the tapped card until it opens.
                CardPlaceholder(tab: tab, large: nameAbove, scale: 1 / max(0.01, scale),
                                opacity: Double(min(1, p * 2)))
            }
            if p < 0.25 {
                Band(tint: tint, height: top).opacity(Double(1 - p * 4))
            }
        }
        .frame(width: screen.width, height: height, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .shadow(color: .black.opacity(0.14 * Double(p)), radius: 12 / max(0.01, scale), y: 4 / max(0.01, scale))
        .scaleEffect(scale, anchor: .topLeading)
        .offset(x: x0 + (target.minX - x0) * p, y: target.minY * p)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .topLeading) {
            if let tab {
                // At the card's own width from the start, so its words are
                // cut once and never again: re-cut on every frame as the
                // width changed, they jumped sideways while going down.
                if nameAbove {
                    CardName(tab: tab, live: true)
                        .frame(width: target.width, height: 30, alignment: .leading)
                        .offset(x: x0 + (target.minX - x0) * p, y: target.minY * p - 30)
                        .opacity(Double(max(0, min(1, (p - 0.15) / 0.6))))
                } else {
                CardName(tab: tab, live: true)
                    .frame(width: target.width)
                    .offset(x: x0 + (target.minX - x0) * p + (screen.width * scale - target.width) / 2,
                            y: target.minY * p + height * scale + 7)
                    .opacity(Double(max(0, min(1, (p - 0.15) / 0.6))))
                }
            }
        }
        // Switch visibility *inside* the animatable view. Disabling
        // animations on Zoom itself also cancelled progress when a tap
        // changed visibility and the destination in the same transaction.
        // Fade the picture and its backing as one surface. Fading each
        // separately shows the dark backing through a white page mid-fade.
        .compositingGroup()
        .opacity(visible ? (returning ? Double(min(1, p / handover)) : 1) : 0)
        .accessibilityHidden(true)
        .transaction { $0.animation = nil }
    }
}
