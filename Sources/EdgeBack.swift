import AVKit
import SwiftUI
import UIKit
import WebKit
import UIKit.UIGestureRecognizerSubclass

// Android-style Back, as in the other Mavskero forks (hupuX, PureTieba, LiLite,
// NeoFreeBird, YTKACE; spec in sidestore-source docs/android-back-gesture.md,
// this file copied from hupuX's and given Lun's own steps): a swipe inward
// from either the left or the right edge of the screen goes back one step —
//
//   1. put the keyboard away (the address field, a page's form);
//   2. close a full-screen video, a sheet's page, then the sheet itself (as a
//      pull-down would);
//   3. put away what Lun has over the page: the field, the page's menu, the
//      Tabs menu, Find on Page, Hide Elements, a peeked link, the sheet of
//      tabs, the sidebar of the wide layout, Reader;
//   4. go back one page in the tab (the page's history);
//   5. a tab a page opened, with nowhere to go back to: close it and return
//      to the tab that opened it, as Chrome on Android does;
//   6. otherwise one more swipe within about 3 s leaves Lun ("再滑一次退出").
//      A browser's root has no feed to refresh, so the first swipe only arms
//      the exit and says so.
//
// It is one recognizer on the window that wins over scrolling, paging and
// WebKit's own back swipe, so the edge always means Back. A second window
// recognizer (`SwipeTapGuard`) makes sure a swipe anywhere else never ends
// as a tap. On the wide layout (TopBar.swift) a third, `SidebarSwipe`, opens
// the sidebar from a swipe right in the middle of the page.

enum EdgeBackPreferences {
    static let enabledKey = "edgeBack.enabled"
    /// The single width every edge used before widths were per edge and
    /// screen. It stays the base the per-edge defaults start from.
    static let legacyWidthKey = "edgeBack.edgeWidth"
    static let hapticsKey = "edgeBack.haptics"
    static let sidesKey = "edgeBack.sides"
    static let defaultWidth: Double = 28
    static let widths: ClosedRange<Double> = 12...64
    /// How far the finger travels inward before letting go goes back.
    static let triggerKey = "edgeBack.trigger"
    static let defaultTrigger: Double = EdgeBackPolicy.defaultTrigger
    static let triggers: ClosedRange<Double> = 30...200

    static var trigger: CGFloat {
        let stored = (UserDefaults.standard.object(forKey: triggerKey) as? NSNumber)?.doubleValue ?? defaultTrigger
        return stored.isFinite ? min(max(stored, triggers.lowerBound), triggers.upperBound) : defaultTrigger
    }

    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static var haptics: Bool { UserDefaults.standard.object(forKey: hapticsKey) as? Bool ?? true }
    static var sides: EdgeBackSides {
        UserDefaults.standard.string(forKey: sidesKey).flatMap(EdgeBackSides.init(rawValue:)) ?? .both
    }

    static func widthKey(_ screen: EdgeBackScreen, _ side: EdgeBackSide) -> String {
        "edgeBack.width.\(screen.rawValue).\(side.rawValue)"
    }

    static func clamped(_ value: Double) -> Double {
        value.isFinite ? min(max(value, widths.lowerBound), widths.upperBound) : defaultWidth
    }

    static func defaultWidth(_ screen: EdgeBackScreen, _ side: EdgeBackSide,
                             defaults: UserDefaults = .standard) -> Double {
        let base = (defaults.object(forKey: legacyWidthKey) as? NSNumber)?.doubleValue ?? defaultWidth
        return EdgeBackWidths.defaultWidth(screen, side, base: clamped(base), clamp: clamped)
    }

    static func width(_ screen: EdgeBackScreen, _ side: EdgeBackSide,
                      defaults: UserDefaults = .standard) -> Double {
        guard let stored = (defaults.object(forKey: widthKey(screen, side)) as? NSNumber)?.doubleValue else {
            return defaultWidth(screen, side, defaults: defaults)
        }
        return clamped(stored)
    }

    static func resetWidths(defaults: UserDefaults = .standard) {
        for screen in EdgeBackScreen.allCases {
            for side in EdgeBackSide.allCases { defaults.removeObject(forKey: widthKey(screen, side)) }
        }
    }
}

enum EdgeBackSides: String, CaseIterable, Identifiable {
    case both, left, right
    var id: String { rawValue }
    var title: String {
        switch self {
        case .both: String(localized: "Both sides")
        case .left: String(localized: "Left side only")
        case .right: String(localized: "Right side only")
        }
    }
}

/// The swipe's geometry, kept free of UIKit for tests.
enum EdgeBackPolicy {
    /// 1 from the left edge, -1 from the right one, nil away from both (or
    /// from a side switched off). A narrow pane reserves at most a quarter
    /// of its width per side.
    static func direction(x: CGFloat, width: CGFloat, left: CGFloat, right: CGFloat,
                          sides: EdgeBackSides = .both) -> CGFloat? {
        guard width.isFinite, width > 0, (0...width).contains(x) else { return nil }
        if x <= min(width / 4, left), sides != .right { return 1 }
        if x >= width - min(width / 4, right), sides != .left { return -1 }
        return nil
    }

    /// The same width on both edges.
    static func direction(x: CGFloat, width: CGFloat, edge: CGFloat,
                          sides: EdgeBackSides = .both) -> CGFloat? {
        direction(x: x, width: width, left: edge, right: edge, sides: sides)
    }

    /// How long after a Back refresh of 首页 one more swipe leaves the app.
    static let exitWindow: TimeInterval = 3

    /// Movement past this many points makes a touch a swipe, never a tap.
    static let swipeSlop: CGFloat = 14

    static func isSwipe(dx: CGFloat, dy: CGFloat) -> Bool {
        hypot(dx, dy) > swipeSlop
    }

    /// Mostly sideways and inward.
    static func isInward(dx: CGFloat, dy: CGFloat, direction: CGFloat) -> Bool {
        dx * direction > 1.75 * abs(dy)
    }

    /// 0.75 of the old fixed 100 pt.
    static let defaultTrigger: CGFloat = 75

    /// The set distance; a narrow pane needs proportionally less (a quarter
    /// of its width at 100 pt).
    static func threshold(width: CGFloat, trigger: CGFloat = defaultTrigger) -> CGFloat {
        min(trigger, width * trigger / 400)
    }

    /// Far enough that letting go goes back, whatever the speed.
    static func armed(distance: CGFloat, width: CGFloat, trigger: CGFloat = defaultTrigger) -> Bool {
        distance >= threshold(width: width, trigger: trigger)
    }

    static func completes(distance: CGFloat, speed: CGFloat, width: CGFloat,
                          trigger: CGFloat = defaultTrigger) -> Bool {
        (distance >= threshold(width: width, trigger: trigger) && speed > -200)
            || (distance >= min(24, trigger) && speed > 500)
    }
}

/// A controller that closes itself its own way (the picture viewer, with its
/// zoom back into the post).
@MainActor protocol EdgeBackClosable: AnyObject {
    func edgeBackClose()
}

/// What Back does once no sheet is up; set by the browser.
@MainActor enum EdgeBackRoot {
    /// Lun's own step for a swipe at this point (the field, a menu, the page's
    /// history, an opened tab), or nil when there is none and the exit is next.
    static var browserStep: ((CGPoint) -> (() -> Void)?)?
    /// Puts the address field away while it is up (before the keyboard step).
    static var field: (() -> (() -> Void)?)?
    /// Until when one more Back leaves the app.
    static var exitArmedUntil: Date? {
        didSet { if exitArmedUntil == nil { EdgeBackToast.dismiss() } }
    }
    /// The touch that armed the exit (see `EdgeBackTouchCounter`).
    static var exitArmedTouch = 0

    /// One more swipe leaves only if it is the very next thing the person does after the
    /// refresh: within the time window, and with no other touch (a tap, a scroll, opening a
    /// page) in between. The swipe itself is the one touch allowed after the refresh.
    static var exitArmed: Bool {
        guard let exitArmedUntil, Date() < exitArmedUntil,
              EdgeBackTouchCounter.count == exitArmedTouch + 1 else { return false }
        return true
    }

    /// Anything that moves the app elsewhere calls this: the next swipe is a fresh start.
    static func disarmExit() {
        if exitArmedUntil != nil { exitArmedUntil = nil }
    }
}

/// Counts touch sequences in the app's windows, without taking part in them, so the
/// double-swipe exit can tell whether anything happened between the two swipes.
final class EdgeBackTouchCounter: UIGestureRecognizer, UIGestureRecognizerDelegate {
    @MainActor static var count = 0

    @MainActor static func install(on window: UIWindow) {
        guard window.gestureRecognizers?.contains(where: { $0 is EdgeBackTouchCounter }) != true else { return }
        window.addGestureRecognizer(EdgeBackTouchCounter())
    }

    init() {
        super.init(target: nil, action: nil)
        delegate = self
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        // A new sequence starts when every finger on the screen is new.
        if (event.allTouches ?? touches).allSatisfy({ $0.phase == .began }) {
            MainActor.assumeIsolated {
                Self.count += 1
                // A second touch since the refresh: the exit offer is over, and its hint goes.
                if EdgeBackRoot.exitArmedUntil != nil, Self.count > EdgeBackRoot.exitArmedTouch + 1 {
                    EdgeBackRoot.disarmExit()
                }
            }
        }
        state = .failed
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    override func canPrevent(_ prevented: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventing: UIGestureRecognizer) -> Bool { false }
}

/// Stacks whose Back is switched off for a moment (a write in progress).
@MainActor enum EdgeBackSuspension {
    private static let suspended = NSHashTable<UINavigationController>.weakObjects()
    static func set(_ isSuspended: Bool, for navigationController: UINavigationController) {
        if isSuspended { suspended.add(navigationController) } else { suspended.remove(navigationController) }
    }
    static func contains(_ navigationController: UINavigationController) -> Bool {
        suspended.contains(navigationController)
    }
}

@MainActor enum EdgeBackStep {
    case keyboard(UIResponder)
    case close(EdgeBackClosable)
    case pop(UINavigationController)
    case dismiss(UIViewController)
    /// A sheet that refuses to close (an unsent draft) is asked, as a
    /// pull-down asks it.
    case attemptDismiss(UIPresentationController)
    case action(() -> Void)
    case home(() -> Void)
    case refresh(() -> Void)
    case exit

    var isPop: Bool {
        if case .pop = self { return true }
        return false
    }

    /// The step Back takes in `window` for a swipe that went down at `point`.
    static func resolve(in window: UIWindow, at point: CGPoint) -> EdgeBackStep? {
        // A window other than the app's own is a full-screen video: Back closes it.
        if let main = EdgeBackMedia.mainWindow, window !== main {
            return .action { EdgeBackMedia.closeFullScreenVideo(in: window) }
        }
        if let player = EdgeBackMedia.presentedPlayer(in: window) {
            return .action { player.dismiss(animated: true) }
        }
        // Lun's own address field goes away whole, keyboard and all, in one step.
        if window.rootViewController?.presentedViewController == nil, let field = EdgeBackRoot.field?() {
            return .action(field)
        }
        if let responder = UIResponder.edgeBackFirstResponder(), responder is UITextInput,
           let view = responder as? UIView, view.window === window {
            return .keyboard(responder)
        }
        guard let root = window.rootViewController else { return nil }
        var top = root
        while let next = top.presentedViewController, next.isBeingDismissed == false { top = next }
        guard top.isBeingPresented == false, top.transitionCoordinator == nil,
              (top is UIAlertController) == false else { return nil }
        if let closable = top as? EdgeBackClosable { return .close(closable) }

        let stacks = visibleStacks(in: top)
        // A stack in the middle of a write keeps the whole screen where it is.
        guard stacks.contains(where: EdgeBackSuspension.contains) == false else { return nil }
        let poppable = stacks.filter(canPop)
        // The column the finger is in first; otherwise the rightmost (the
        // open detail in the split layout).
        if let stack = poppable.first(where: { frame(of: $0, in: window).contains(point) })
            ?? poppable.max(by: { frame(of: $0, in: window).maxX < frame(of: $1, in: window).maxX }) {
            return .pop(stack)
        }

        if top !== root {
            if let sheet = top.presentationController,
               sheet.delegate?.presentationControllerShouldDismiss?(sheet) == false {
                return .attemptDismiss(sheet)
            }
            if top.isModalInPresentation { return nil }
            return .dismiss(top)
        }
        if let step = EdgeBackRoot.browserStep?(point) { return .action(step) }
        if EdgeBackRoot.exitArmed { return .exit }
        return .refresh({})
    }

    private static func canPop(_ nav: UINavigationController) -> Bool {
        guard nav.viewControllers.count > 1, let top = nav.topViewController,
              nav.visibleViewController === top, top.navigationItem.hidesBackButton == false,
              nav.presentedViewController == nil, nav.transitionCoordinator == nil else { return false }
        return true
    }

    private static func frame(of nav: UINavigationController, in window: UIWindow) -> CGRect {
        nav.view.convert(nav.view.bounds, to: window)
    }

    /// Navigation stacks on screen under `controller`, innermost included.
    private static func visibleStacks(in controller: UIViewController) -> [UINavigationController] {
        var found: [UINavigationController] = []
        func visit(_ controller: UIViewController) {
            guard let view = controller.viewIfLoaded, view.window != nil, view.isHidden == false,
                  view.alpha > 0.01 else { return }
            if let nav = controller as? UINavigationController { found.append(nav) }
            for child in controller.children { visit(child) }
        }
        visit(controller)
        return found
    }

    func perform() {
        switch self {
        case .refresh, .exit: break
        default: EdgeBackRoot.disarmExit()
        }
        switch self {
        case let .keyboard(responder):
            responder.resignFirstResponder()
        case let .close(closable):
            closable.edgeBackClose()
        case let .pop(nav):
            nav.popViewController(animated: true)
        case let .dismiss(controller):
            // Close it the way a pull-down does, so SwiftUI resets the state
            // that presented it.
            let sheet = controller.presentationController
            if let sheet { sheet.delegate?.presentationControllerWillDismiss?(sheet) }
            controller.dismiss(animated: true) {
                if let sheet { sheet.delegate?.presentationControllerDidDismiss?(sheet) }
            }
        case let .attemptDismiss(sheet):
            sheet.delegate?.presentationControllerDidAttemptToDismiss?(sheet)
        case let .action(action):
            action()
        case let .home(action):
            EdgeBackRoot.exitArmedUntil = nil
            action()
        case let .refresh(action):
            action()
            EdgeBackRoot.exitArmedUntil = Date().addingTimeInterval(EdgeBackPolicy.exitWindow)
            EdgeBackRoot.exitArmedTouch = EdgeBackTouchCounter.count
        case .exit:
            EdgeBackRoot.exitArmedUntil = nil
            // Back to the home screen, as Android's Back leaves the app.
            UIControl().sendAction(#selector(URLSessionTask.suspend), to: UIApplication.shared, for: nil)
        }
    }

    /// The arrow's symbol for this step.
    var symbol: String? {
        switch self {
        case .refresh: "rectangle.portrait.and.arrow.right"
        case .exit: "rectangle.portrait.and.arrow.right"
        default: nil
        }
    }
}

/// Installs Back on the window that hosts it.
struct EdgeBackInstaller: UIViewRepresentable {
    func makeUIView(context: Context) -> Marker { Marker() }
    func updateUIView(_ view: Marker, context: Context) {}

    final class Marker: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window else { return }
            EdgeBackMedia.mainWindow = window
            WindowEdgeBack.install(on: window)
            SidebarSwipe.install(on: window)
            WindowEdgeBack.installOnNewWindows()
            // In the default mode alone: never while something scrolls.
            perform(#selector(prepareVolume), with: nil, afterDelay: 2, inModes: [.default])
        }

        @objc private func prepareVolume() { VideoVolume.shared.prepare() }
    }
}

@MainActor final class WindowEdgeBack: NSObject {
    private static var key: UInt8 = 0
    private weak var window: UIWindow?
    private var step: EdgeBackStep?
    private var transition: EdgeBackPopTransition?
    private var indicator: EdgeBackIndicator?
    private var armed = false
    private let haptics = UIImpactFeedbackGenerator(style: .medium)

    static func install(on window: UIWindow) {
        guard objc_getAssociatedObject(window, &key) == nil else { return }
        let back = WindowEdgeBack(window: window)
        let pan = EdgeBackPan(
            canStart: { [weak back] point in back?.prepare(at: point) == true },
            handle: { [weak back] pan in back?.drag(pan) }
        )
        window.addGestureRecognizer(pan)
        window.addGestureRecognizer(VideoSeekPan())
        window.addGestureRecognizer(VideoSpeedHold())
        window.addGestureRecognizer(SwipeTapGuard())
        EdgeBackTouchCounter.install(on: window)
        objc_setAssociatedObject(window, &key, back, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private init(window: UIWindow) { self.window = window }

    private nonisolated(unsafe) static var windowObserver: NSObjectProtocol?

    /// Video played from a post goes full screen in a window of its own (WebKit's player):
    /// Back must work there too, so every window that shows up gets it.
    static func installOnNewWindows() {
        guard windowObserver == nil else { return }
        windowObserver = NotificationCenter.default.addObserver(
            forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: .main
        ) { note in
            MainActor.assumeIsolated {
                guard let window = note.object as? UIWindow,
                      String(describing: type(of: window)).contains("Keyboard") == false,
                      String(describing: type(of: window)).contains("TextEffects") == false
                else { return }
                install(on: window)
            }
        }
    }

    private func prepare(at point: CGPoint) -> Bool {
        // A pop whose transition ended without calling back would leave its
        // driver behind and Back off for good: let it go.
        if let transition, transition.isFinished { self.transition = nil }
        guard transition == nil, let window else { return false }
        step = EdgeBackStep.resolve(in: window, at: point)
        return step != nil
    }

    private func drag(_ pan: EdgeBackPan) {
        guard let host = pan.view else { return }
        let width = host.bounds.width
        let translation = pan.translation(in: host)
        let distance = translation.x * pan.inward
        switch pan.state {
        case .began:
            armed = false
            if EdgeBackPreferences.haptics { haptics.prepare() }
            guard let step, let start = pan.start else { return }
            if case let .pop(nav) = step, UIAccessibility.isReduceMotionEnabled == false {
                let driver = EdgeBackPopTransition()
                transition = driver
                driver.begin(in: nav, fromRight: pan.inward < 0) { [weak self] in self?.transition = nil }
            } else {
                let arrow = EdgeBackIndicator(fromRight: pan.inward < 0, symbol: step.symbol)
                host.addSubview(arrow)
                arrow.place(edgeX: pan.inward > 0 ? 0 : width, y: start.y)
                indicator = arrow
            }
        case .changed:
            let nowArmed = EdgeBackPolicy.armed(distance: distance, width: width,
                                                trigger: EdgeBackPreferences.trigger)
            if nowArmed, armed == false, EdgeBackPreferences.haptics { haptics.impactOccurred() }
            armed = nowArmed
            transition?.update(min(1, max(0, distance / max(1, width))))
            indicator?.update(distance: distance, armed: nowArmed)
        case .ended:
            let completed = EdgeBackPolicy.completes(
                distance: distance, speed: pan.velocity(in: host).x * pan.inward, width: width,
                trigger: EdgeBackPreferences.trigger)
            if let transition {
                transition.end(finish: completed)
            } else if completed, let step {
                step.perform()
                if case .refresh = step { confirmRefresh() }
            }
            finishIndicator()
        case .cancelled, .failed:
            transition?.end(finish: false)
            finishIndicator()
        default:
            break
        }
    }

    /// A firmer tap than Back's, and the hint that one more swipe leaves.
    private func confirmRefresh() {
        if EdgeBackPreferences.haptics {
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        }
        if let window {
            EdgeBackToast.show(String(localized: "Swipe again to leave"), in: window, for: EdgeBackPolicy.exitWindow)
        }
    }

    private func finishIndicator() {
        indicator?.dismiss()
        indicator = nil
        step = nil
        armed = false
    }
}

/// Resolves the edge swipe at the UIKit level, before scroll views, paging
/// and the system's own Back start.
private final class EdgeBackPan: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
    private let canStart: (CGPoint) -> Bool
    private let handle: (EdgeBackPan) -> Void
    private(set) var inward: CGFloat = 1
    private(set) var start: CGPoint?
    private weak var startTouch: UITouch?

    init(canStart: @escaping (CGPoint) -> Bool, handle: @escaping (EdgeBackPan) -> Void) {
        self.canStart = canStart
        self.handle = handle
        super.init(target: nil, action: nil)
        delegate = self
        maximumNumberOfTouches = 1
        // A tap that starts in the strip (a sidebar button on the inner
        // screen) gets its touch-up at once, not after Back gives up.
        delaysTouchesEnded = false
        addTarget(self, action: #selector(changed))
    }

    @objc private func changed() { handle(self) }

    /// Others cannot keep Back from beginning.
    override func canBePrevented(by preventing: UIGestureRecognizer) -> Bool { false }

    override func reset() {
        super.reset()
        start = nil
        startTouch = nil
    }

    /// A touch sequence UIKit cut short (a rotation, a fold, a cover) can end
    /// without `reset`; a stale start would make every later touch count as
    /// the same swipe.
    private var stale: Bool {
        guard start != nil else { return false }
        guard let finger = startTouch else { return true }
        return finger.phase == .ended || finger.phase == .cancelled
    }

    private func direction(at point: CGPoint) -> CGFloat? {
        guard let host = view else { return nil }
        let screen = EdgeBackScreen.of(host as? UIWindow ?? host.window)
        return EdgeBackPolicy.direction(
            x: point.x - host.bounds.minX, width: host.bounds.width,
            left: EdgeBackPreferences.width(screen, .left), right: EdgeBackPreferences.width(screen, .right),
            sides: EdgeBackPreferences.sides)
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard EdgeBackPreferences.enabled, let host = view else { return false }
        if stale {
            start = nil
            startTouch = nil
            if state != .possible {
                // Stuck mid-gesture: switching it off and on makes UIKit reset it.
                DispatchQueue.main.async { [weak self] in
                    self?.isEnabled = false
                    self?.isEnabled = true
                }
                return false
            }
        }
        if start != nil { return true }
        let position = touch.location(in: host)
        guard direction(at: position) != nil else { return false }
        start = position
        startTouch = touch
        return true
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let host = view, let start, let direction = direction(at: start) else { return false }
        let movement = translation(in: host)
        let sample = movement == .zero ? velocity(in: host) : movement
        guard EdgeBackPolicy.isInward(dx: sample.x, dy: sample.y, direction: direction) else { return false }
        // What Back would do is worked out only once the finger really
        // swipes: doing it on touch-down (it asks the responder chain for
        // the first responder) cost taps that start in the strip, such as
        // the sidebar buttons on the inner screen.
        guard canStart(start) else { return false }
        inward = direction
        return true
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard let host = view, let otherView = other.view, otherView.isDescendant(of: host) else { return false }
        // Only drags wait for Back: scrolling, paging, the system's own Back
        // and the app's pans. Anything that delivers a tap (SwiftUI's own
        // recognizer, a scroll view's or the system gate's held-back touch
        // down) must not, or a tap on a button inside the strip (the sidebar
        // on the inner screen) is lost. When Back begins it still cancels
        // the touch in the views, and SwipeTapGuard keeps a swipe from
        // ending as a tap.
        return other is UIPanGestureRecognizer
    }
}

/// Drives a pop with the finger: the page slides off toward the side the
/// finger moves to. The navigation controller's own delegate (SwiftUI's,
/// which keeps the path binding in step) gets every other callback.
@MainActor private final class EdgeBackPopTransition: NSObject, UINavigationControllerDelegate {
    private let interaction = UIPercentDrivenInteractiveTransition()
    private weak var original: UINavigationControllerDelegate?
    private weak var nav: UINavigationController?
    private var animator: EdgeBackSlideAnimator?
    private(set) var isFinished = false

    func begin(in nav: UINavigationController, fromRight: Bool, completion: @escaping () -> Void) {
        self.nav = nav
        original = nav.delegate
        animator = EdgeBackSlideAnimator(fromRight: fromRight)
        interaction.completionCurve = .easeOut
        nav.delegate = self
        let popped = nav.popViewController(animated: true)
        let finish = { [weak self] in
            guard let self else { return }
            if let nav = self.nav, nav.delegate === self { nav.delegate = self.original }
            self.isFinished = true
            completion()
        }
        if popped != nil, let coordinator = nav.transitionCoordinator,
           coordinator.animate(alongsideTransition: nil, completion: { _ in finish() }) {
            return
        }
        finish()
    }

    func update(_ progress: CGFloat) { interaction.update(progress) }

    func end(finish: Bool) {
        if finish { interaction.finish() } else { interaction.cancel() }
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        if original?.responds(to: selector) == true { return original }
        return super.forwardingTarget(for: selector)
    }

    func navigationController(_ nav: UINavigationController,
                              animationControllerFor operation: UINavigationController.Operation,
                              from fromVC: UIViewController,
                              to toVC: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        if operation == .pop { return animator }
        return original?.navigationController?(nav, animationControllerFor: operation, from: fromVC, to: toVC)
    }

    func navigationController(_ nav: UINavigationController,
                              interactionControllerFor animation: UIViewControllerAnimatedTransitioning)
        -> UIViewControllerInteractiveTransitioning? {
        if animation === animator { return interaction }
        return original?.navigationController?(nav, interactionControllerFor: animation)
    }
}

/// The page leaves toward the side the finger moves to; the one below comes
/// back from a little way off that side, out of a light dimming.
private final class EdgeBackSlideAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let fromRight: Bool
    init(fromRight: Bool) { self.fromRight = fromRight }

    func transitionDuration(using context: UIViewControllerContextTransitioning?) -> TimeInterval { 0.32 }

    func animateTransition(using context: UIViewControllerContextTransitioning) {
        guard let fromView = context.view(forKey: .from), let toView = context.view(forKey: .to),
              let toController = context.viewController(forKey: .to) else {
            context.completeTransition(false)
            return
        }
        let container = context.containerView
        toView.frame = context.finalFrame(for: toController)
        container.insertSubview(toView, belowSubview: fromView)
        let width = container.bounds.width
        let outward: CGFloat = fromRight ? -1 : 1
        let dim = UIView(frame: toView.frame)
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.12)
        container.insertSubview(dim, aboveSubview: toView)
        toView.transform = CGAffineTransform(translationX: -outward * width * 0.3, y: 0)
        fromView.layer.shadowColor = UIColor.black.cgColor
        fromView.layer.shadowOpacity = 0.12
        fromView.layer.shadowRadius = 8
        UIView.animate(withDuration: transitionDuration(using: context), delay: 0,
                       options: context.isInteractive ? .curveLinear : .curveEaseOut) {
            fromView.transform = CGAffineTransform(translationX: outward * width, y: 0)
            toView.transform = .identity
            dim.alpha = 0
        } completion: { _ in
            let cancelled = context.transitionWasCancelled
            fromView.transform = .identity
            toView.transform = .identity
            fromView.layer.shadowOpacity = 0
            dim.removeFromSuperview()
            if cancelled { toView.removeFromSuperview() }
            context.completeTransition(cancelled == false)
        }
    }
}

/// Android's Back arrow: comes in from the edge with the finger and fills
/// in once letting go will go back.
private final class EdgeBackIndicator: UIView {
    private let fromRight: Bool
    private let arrow = UIImageView()
    private let size: CGFloat = 40
    private var edgeX: CGFloat = 0

    init(fromRight: Bool, symbol: String? = nil) {
        self.fromRight = fromRight
        super.init(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        isUserInteractionEnabled = false
        layer.cornerRadius = size / 2
        backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.95)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 2)
        arrow.image = UIImage(systemName: symbol ?? (fromRight ? "chevron.right" : "chevron.left"),
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .bold))
        arrow.tintColor = .secondaryLabel
        arrow.contentMode = .center
        arrow.frame = bounds
        addSubview(arrow)
        alpha = 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func place(edgeX: CGFloat, y: CGFloat) {
        self.edgeX = edgeX
        center = CGPoint(x: edgeX - (fromRight ? -size / 2 : size / 2), y: y)
    }

    func update(distance: CGFloat, armed: Bool) {
        let travel = min(max(distance, 0) * 0.5, size + 8)
        let inward: CGFloat = fromRight ? -1 : 1
        center.x = edgeX - inward * size / 2 + inward * travel
        alpha = min(1, max(0, distance) / 40)
        let tint: UIColor = armed ? .tintColor : .secondaryLabel
        if arrow.tintColor != tint {
            UIView.animate(withDuration: 0.12) {
                self.arrow.tintColor = tint
                self.transform = armed ? CGAffineTransform(scaleX: 1.1, y: 1.1) : .identity
            }
        }
    }

    func dismiss() {
        UIView.animate(withDuration: 0.18, animations: { self.alpha = 0 }) { _ in self.removeFromSuperview() }
    }
}

/// A touch that moved like a swipe never ends as a tap, anywhere in the app:
/// a swipe meant for Back that started outside the edge strip, or any other
/// drag that nothing scrolled, must not open whatever the finger started on.
///
/// Once one finger has moved past `slop`:
/// - UIKit: the touch is withdrawn from the views (buttons, controls, list
///   cells), and a scroll view's held-back "down" is dropped. A sideways swipe in a
///   vertical list never scrolls, so on lift the held "down" and "up" would
///   otherwise reach the row together, as a tap.
/// - SwiftUI (iOS 18+): buttons and tap gestures live in one recognizer per
///   hosting view, together with the app's drags. When the swipe is inside a
///   scroll view that did not scroll, has gone `swiftUICancelDistance` and no
///   SwiftUI drag reported itself (`notingSwipeTapGuard()`), that recognizer
///   is reset, which calls the tap off.
///
/// Gesture recognizers keep their touches, so scrolling, paging, pinching,
/// context menus and the app's pans work as before. Sliders, switches and
/// other tracking controls, text, web views, the system video player and
/// views marked `swipeTapGuardExempt()` keep their drags.
final class SwipeTapGuard: UIGestureRecognizer, UIGestureRecognizerDelegate {
    static let slop = EdgeBackPolicy.swipeSlop
    /// Every drag in the app starts well before this (their minimum distances
    /// are at most 24pt), so by now a drag has had its chance to report.
    static let swiftUICancelDistance: CGFloat = 40

    private nonisolated(unsafe) static var dragNoted = false
    /// A SwiftUI drag started during the current touch: leave SwiftUI alone.
    nonisolated static func noteDrag() { dragNoted = true }

    /// Puts a guard on every window, now and as windows appear.
    @MainActor static func installOnAllWindows() {
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] { install(on: window) }
        }
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: .main
        ) { note in
            MainActor.assumeIsolated {
                if let window = note.object as? UIWindow { install(on: window) }
            }
        }
    }
    private nonisolated(unsafe) static var observer: NSObjectProtocol?

    @MainActor static func install(on window: UIWindow) {
        guard window.gestureRecognizers?.contains(where: { $0 is SwipeTapGuard }) != true else { return }
        window.addGestureRecognizer(SwipeTapGuard())
    }

    private var start: CGPoint?
    private var swiftUICancelled = false
    private let scrollViews = NSHashTable<UIScrollView>.weakObjects()
    private let swiftUIRecognizers = NSHashTable<UIGestureRecognizer>.weakObjects()

    init() {
        super.init(target: nil, action: nil)
        delegate = self
        cancelsTouchesInView = true
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard start == nil, touches.count == 1, event.allTouches?.count ?? 0 <= 1,
              let touch = touches.first, let view else {
            if state == .possible { state = .failed }
            return
        }
        Self.dragNoted = false
        start = touch.location(in: view)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let start, let view, let touch = touches.first else { return }
        let point = touch.location(in: view)
        let distance = hypot(point.x - start.x, point.y - start.y)
        switch state {
        case .possible:
            if event.allTouches?.count ?? 0 > 1 {
                state = .failed
                return
            }
            guard distance > Self.slop else { return }
            if Self.keepsDrag(touch, at: start, in: view) {
                state = .failed
                return
            }
            for recognizer in touch.gestureRecognizers ?? [] {
                if Self.holdsTouches(recognizer) {
                    recognizer.isEnabled = false
                    recognizer.isEnabled = true
                } else if Self.isSwiftUIResponder(recognizer) {
                    swiftUIRecognizers.add(recognizer)
                }
            }
            var ancestor = touch.view
            while let current = ancestor {
                if let scrollView = current as? UIScrollView { scrollViews.add(scrollView) }
                ancestor = current.superview
            }
            // A SwiftUI drag that already owns the swipe (a pager) keeps it
            // whole; cancelling under it leaves the next taps swallowed.
            // Otherwise SwiftUI's own views get their taps from the
            // recognizer above, except List rows, whose cells select on the
            // touch itself.
            cancelsTouchesInView = Self.dragNoted == false
                && (Self.isSwiftUIView(touch.view) == false || Self.isInCell(touch.view))
            state = .began
        case .began, .changed:
            state = .changed
            guard swiftUICancelled == false, distance > Self.swiftUICancelDistance,
                  Self.dragNoted == false, scrollViewsAreStill else { return }
            swiftUICancelled = true
            for recognizer in swiftUIRecognizers.allObjects {
                recognizer.isEnabled = false
                recognizer.isEnabled = true
            }
        default:
            break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .began || state == .changed ? .ended : .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .began || state == .changed ? .cancelled : .failed
    }

    override func reset() {
        super.reset()
        start = nil
        cancelsTouchesInView = true
        swiftUICancelled = false
        scrollViews.removeAllObjects()
        swiftUIRecognizers.removeAllObjects()
    }

    /// Never in anyone's way: it only takes the touch away from views.
    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    override func canPrevent(_ prevented: UIGestureRecognizer) -> Bool { false }

    /// The touch is inside a scroll view, and none of them is scrolling.
    private var scrollViewsAreStill: Bool {
        let all = scrollViews.allObjects
        return all.isEmpty == false && all.allSatisfy {
            let state = $0.panGestureRecognizer.state
            return state != .began && state != .changed
        }
    }

    /// UIScrollView's private recognizer that delays touches to its content.
    private static func holdsTouches(_ recognizer: UIGestureRecognizer) -> Bool {
        recognizer.delaysTouchesBegan && recognizer.view is UIScrollView
            && (recognizer is UIPanGestureRecognizer) == false
    }

    private static let swiftUIBundle = Bundle(for: UIHostingController<EmptyView>.self)

    /// A view SwiftUI made itself (not a UIKit view hosted inside it).
    private static func isSwiftUIView(_ view: UIView?) -> Bool {
        guard let view else { return false }
        return Bundle(for: type(of: view)) == swiftUIBundle
    }

    private static func isInCell(_ view: UIView?) -> Bool {
        var current = view
        while let candidate = current {
            if candidate is UICollectionViewCell || candidate is UITableViewCell { return true }
            current = candidate.superview
        }
        return false
    }

    /// SwiftUI's recognizer that runs a hosting view's gestures.
    private static func isSwiftUIResponder(_ recognizer: UIGestureRecognizer) -> Bool {
        NSStringFromClass(type(of: recognizer)).contains("ResponderGestureRecognizer")
    }

    /// Views whose own drag is the point of touching them.
    private static func keepsDrag(_ touch: UITouch, at start: CGPoint, in window: UIView) -> Bool {
        var view = touch.view
        while let current = view {
            if current is UITextInput || current is UIDatePicker || current is UIPickerView {
                return true
            }
            // Sliders, switches, scrubbers: controls that track the finger.
            // Plain buttons are what the guard is for.
            if current is UIControl, (current is UIButton) == false {
                return true
            }
            if NSStringFromClass(type(of: current)).hasPrefix("WK") { return true }
            view = current.superview
        }
        // The system video player's scrubber and controls.
        var responder: UIResponder? = touch.view
        while let current = responder {
            if current is AVPlayerViewController { return true }
            responder = current.next
        }
        return SwipeTapGuardExemption.contains(start, in: window)
    }
}

/// Areas whose drags must keep their touches.
@MainActor enum SwipeTapGuardExemption {
    fileprivate static let markers = NSHashTable<UIView>.weakObjects()

    static func contains(_ point: CGPoint, in window: UIView) -> Bool {
        markers.allObjects.contains { marker in
            guard marker.window === window else { return false }
            return marker.convert(marker.bounds, to: window).contains(point)
        }
    }
}

private struct SwipeTapGuardExemptMarker: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        SwipeTapGuardExemption.markers.add(view)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

extension View {
    /// Keeps this area's own drags from being taken away by `SwipeTapGuard`.
    func swipeTapGuardExempt() -> some View {
        background(SwipeTapGuardExemptMarker().accessibilityHidden(true))
    }
}

extension Gesture where Value == DragGesture.Value {
    /// Tells `SwipeTapGuard` this drag is running, so it leaves SwiftUI alone.
    func notingSwipeTapGuard() -> _ChangedGesture<Self> {
        onChanged { _ in SwipeTapGuard.noteDrag() }
    }
}

/// A short message at the bottom of the window, like Android's toast.
@MainActor enum EdgeBackToast {
    private static weak var current: UIView?

    /// Takes the message away at once (the thing it announced no longer holds).
    static func dismiss() {
        guard let label = current else { return }
        current = nil
        UIView.animate(withDuration: 0.15, animations: { label.alpha = 0 }) { _ in label.removeFromSuperview() }
    }

    static func show(_ text: String, in window: UIWindow, for duration: TimeInterval) {
        current?.removeFromSuperview()
        let label = PaddedLabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .label
        label.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.96)
        label.layer.cornerRadius = 18
        label.layer.masksToBounds = true
        label.isUserInteractionEnabled = false
        label.accessibilityTraits = .staticText
        let size = label.intrinsicContentSize
        let bottom = window.safeAreaInsets.bottom + 96
        label.frame = CGRect(x: (window.bounds.width - size.width) / 2,
                             y: window.bounds.height - bottom - size.height,
                             width: size.width, height: size.height)
        label.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin]
        label.alpha = 0
        window.addSubview(label)
        current = label
        UIAccessibility.post(notification: .announcement, argument: text)
        UIView.animate(withDuration: 0.18) { label.alpha = 1 }
        UIView.animate(withDuration: 0.25, delay: max(0, duration - 0.25), options: [], animations: {
            label.alpha = 0
        }) { _ in label.removeFromSuperview() }
    }

    private final class PaddedLabel: UILabel {
        override var intrinsicContentSize: CGSize {
            let size = super.intrinsicContentSize
            return CGSize(width: size.width + 32, height: size.height + 16)
        }
        override func drawText(in rect: CGRect) {
            super.drawText(in: rect.insetBy(dx: 16, dy: 8))
        }
    }
}

@MainActor private weak var edgeBackFoundResponder: UIResponder?
extension UIResponder {
    @objc private func edgeBackCaptureFirstResponder(_ sender: Any?) { edgeBackFoundResponder = self }
    /// The app's current first responder, if any.
    @MainActor static func edgeBackFirstResponder() -> UIResponder? {
        edgeBackFoundResponder = nil
        UIApplication.shared.sendAction(#selector(edgeBackCaptureFirstResponder(_:)), to: nil, from: nil, for: nil)
        return edgeBackFoundResponder
    }
}


// MARK: - Strip width per edge and screen

/// The screen a window is on. The iPhone Duo's inner screen (and an iPad) is
/// at least 600 pt on its short side; the outer screen and every other iPhone
/// are narrower.
enum EdgeBackScreen: String, CaseIterable, Identifiable, Sendable {
    case outer, inner
    var id: String { rawValue }
    var title: String { self == .outer ? String(localized: "outer screen") : String(localized: "inner screen") }

    /// "Outer screen, left" and the like, for a width's slider and its band.
    static func name(_ screen: EdgeBackScreen, _ side: EdgeBackSide) -> String {
        switch (screen, side) {
        case (.outer, .left): String(localized: "Outer screen, left")
        case (.outer, .right): String(localized: "Outer screen, right")
        case (.inner, .left): String(localized: "Inner screen, left")
        case (.inner, .right): String(localized: "Inner screen, right")
        }
    }

    static func of(size: CGSize) -> Self {
        min(size.width, size.height) >= 600 ? .inner : .outer
    }

    @MainActor static func of(_ window: UIWindow?) -> Self {
        guard let window else { return .outer }
        return of(size: window.windowScene?.screen.bounds.size ?? window.bounds.size)
    }
}

enum EdgeBackSide: String, CaseIterable, Identifiable, Sendable {
    case left, right
    var id: String { rawValue }
    var title: String { self == .left ? String(localized: "left") : String(localized: "right") }
}

enum EdgeBackWidths {
    /// On the inner screen the case's raised rim runs along the left edge, so
    /// its strip starts 40% wider than the others.
    static let innerLeftFactor = 1.4

    /// `base` is the width the app used for every edge before (or the one the
    /// person had set); three edges keep it, the inner screen's left one grows.
    static func defaultWidth(_ screen: EdgeBackScreen, _ side: EdgeBackSide, base: Double,
                             clamp: (Double) -> Double = { $0 }) -> Double {
        guard screen == .inner, side == .left else { return clamp(base) }
        return clamp((base * innerLeftFactor).rounded())
    }
}

/// While a width slider moves: a see-through band along that edge of the
/// window, exactly as wide as the strip, so the width is judged on the screen
/// itself.
@MainActor enum EdgeWidthPreview {
    private static weak var band: EdgeWidthBandView?
    private static var hideWork: DispatchWorkItem?

    static func show(side: EdgeBackSide, width: CGFloat, text: String) {
        hideWork?.cancel()
        hideWork = nil
        guard let window = keyWindow() else { return }
        let view: EdgeWidthBandView
        if let band, band.superview === window {
            view = band
        } else {
            band?.removeFromSuperview()
            view = EdgeWidthBandView(frame: window.bounds)
            view.alpha = 0
            window.addSubview(view)
            band = view
            UIView.animate(withDuration: 0.15) { view.alpha = 1 }
        }
        window.bringSubviewToFront(view)
        view.update(side: side, width: width, text: text)
    }

    /// Fades the band out after `delay`, unless it is shown again first.
    static func hide(after delay: TimeInterval = 0.6) {
        hideWork?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { fade() } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Shown for a moment: a step from VoiceOver or a reset.
    static func flash(side: EdgeBackSide, width: CGFloat, text: String) {
        show(side: side, width: width, text: text)
        hide(after: 1)
    }

    /// What the band's label says: the edge, its width, and a note when the
    /// slider is for the other screen (the band then only shows the size).
    static func label(screen: EdgeBackScreen, side: EdgeBackSide, width: Double) -> String {
        var text = String(localized: "\(EdgeBackScreen.name(screen, side)) \(Int(width.rounded())) pt")
        if let window = keyWindow(), EdgeBackScreen.of(window) != screen {
            text += " · " + String(localized: "now on the \(EdgeBackScreen.of(window).title)")
        }
        return text
    }

    private static func fade() {
        hideWork = nil
        guard let view = band else { return }
        band = nil
        UIView.animate(withDuration: 0.25, animations: { view.alpha = 0 }) { _ in view.removeFromSuperview() }
    }

    private static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.filter { $0.activationState == .foregroundActive }
        return (active + scenes).lazy.flatMap(\.windows).first(where: \.isKeyWindow)
            ?? active.first?.windows.first
    }
}

private final class EdgeWidthBandView: UIView {
    private let fill = UIView()
    private let line = UIView()
    private let label = UILabel()
    private let pill = UIView()
    private var side: EdgeBackSide = .left
    private var width: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        pill.backgroundColor = UIColor.black.withAlphaComponent(0.72)
        pill.layer.cornerRadius = 10
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        [fill, line, pill].forEach(addSubview)
        pill.addSubview(label)
        tintColorDidChange()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        fill.backgroundColor = tintColor.withAlphaComponent(0.3)
        line.backgroundColor = tintColor.withAlphaComponent(0.95)
    }

    func update(side: EdgeBackSide, width: CGFloat, text: String) {
        self.side = side
        self.width = width
        label.text = text
        setNeedsLayout()
        layoutIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let strip = min(max(0, width), bounds.width)
        let left = side == .left
        fill.frame = CGRect(x: left ? 0 : bounds.width - strip, y: 0, width: strip, height: bounds.height)
        line.frame = CGRect(x: left ? strip - 1 : bounds.width - strip - 1, y: 0, width: 2, height: bounds.height)
        let size = label.sizeThatFits(CGSize(width: bounds.width, height: 40))
        let pillSize = CGSize(width: size.width + 20, height: size.height + 10)
        let x = left ? strip + 10 : bounds.width - strip - 10 - pillSize.width
        pill.frame = CGRect(origin: CGPoint(x: x, y: (bounds.height - pillSize.height) / 2), size: pillSize)
        label.frame = pill.bounds.insetBy(dx: 10, dy: 5)
    }
}

/// The width slider for one edge of one screen. Moving it shows the band.
struct EdgeWidthSlider: View {
    let screen: EdgeBackScreen
    let side: EdgeBackSide
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(EdgeBackScreen.name(screen, side))
                Spacer(minLength: 8)
                Text("\(Int(value.rounded())) pt")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: tracked, in: range, step: step) { isEditing in
                editing = isEditing
                if isEditing { preview() } else { EdgeWidthPreview.hide() }
            }
            .accessibilityLabel(String(localized: "\(EdgeBackScreen.name(screen, side)) swipe width"))
            .accessibilityValue("\(Int(value.rounded())) pt")
        }
        .onDisappear { EdgeWidthPreview.hide(after: 0) }
    }

    private var tracked: Binding<Double> {
        Binding(get: { value }, set: { next in
            value = next
            if editing { preview() } else { flash() }
        })
    }

    private func preview() {
        EdgeWidthPreview.show(side: side, width: value,
                              text: EdgeWidthPreview.label(screen: screen, side: side, width: value))
    }

    private func flash() {
        EdgeWidthPreview.flash(side: side, width: value,
                               text: EdgeWidthPreview.label(screen: screen, side: side, width: value))
    }
}

// MARK: - Full-screen video

/// Video in a post plays in WebKit's own full-screen player, which lives in a window of its
/// own; Back closes it the way its Done button does.
@MainActor enum EdgeBackMedia {
    static weak var mainWindow: UIWindow?
    private static let webViews = NSHashTable<WKWebView>.weakObjects()

    static func register(_ webView: WKWebView) { webViews.add(webView) }

    static func closeFullScreenVideo(in window: UIWindow) {
        for webView in webViews.allObjects {
            webView.closeAllMediaPresentations {}
        }
        // A player controller shown in that window (not WebKit's): dismiss it.
        if let root = window.rootViewController {
            var top = root
            while let next = top.presentedViewController { top = next }
            if top !== root { top.dismiss(animated: true) }
        }
    }

    /// A system video player presented over the app's own window.
    static func presentedPlayer(in window: UIWindow) -> UIViewController? {
        guard var top = window.rootViewController else { return nil }
        while let next = top.presentedViewController, next.isBeingDismissed == false { top = next }
        return top is AVPlayerViewController ? top : nil
    }
}
