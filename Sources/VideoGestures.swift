import AVFoundation
import MediaPlayer
import UIKit
import WebKit

enum VideoGesture {
    case seek, brightness, volume

    static let holdKey = "video.hold"
    static let verticalKey = "video.vertical"
    static let brightnessKey = "video.brightness"
    static let volumeKey = "video.volume"
    static let standard = 30.0
    static let range = 5.0...100.0

    /// How far in from each side of a player a vertical drag counts. The
    /// middle is left to the page: to scroll it, or to leave full screen.
    static func strip(_ width: CGFloat) -> CGFloat { min(width * 0.2, 140) }

    /// `reach` is where in the window a drag can start at all: the strips are
    /// measured from there, not from under the back swipe's edges.
    static func direction(_ delta: CGPoint, startX: CGFloat, player: CGRect,
                          reach: ClosedRange<CGFloat> = -.infinity ... .infinity,
                          seekable: Bool, vertical: Bool) -> Self? {
        if abs(delta.x) > abs(delta.y) * 1.6 { return seekable ? .seek : nil }
        guard vertical, abs(delta.y) > abs(delta.x) * 1.4 else { return nil }
        let strip = strip(player.width)
        if startX <= max(player.minX, reach.lowerBound) + strip { return .brightness }
        if startX >= min(player.maxX, reach.upperBound) - strip { return .volume }
        return nil
    }

    /// Distance is measured from touch-down, not accumulated in rounded
    /// steps. The same drag works in a short embed and in full screen.
    static func level(from origin: Double, dy: CGFloat, height: CGFloat, percent: Double) -> Double {
        guard height.isFinite, height > 0, dy.isFinite else { return origin }
        let change = range.contains(percent) ? percent : standard
        return min(1, max(0, origin - Double(dy / height) * 2 * change / 100))
    }
}

/// Both recognizers receive a touch before the page's isolated touchstart
/// hit test. Resolve the player only once UIKit has recognized a gesture.
@MainActor private struct VideoTouch {
    let start: CGPoint
    weak var web: WKWebView?
    let fullscreen: String?
    /// The window less the edges the back swipe has.
    let reach: ClosedRange<CGFloat>

    init?(_ touch: UITouch, in view: UIView?) {
        guard let window = view as? UIWindow, let main = EdgeBackMedia.mainWindow,
              window.windowScene === main.windowScene else { return nil }
        start = touch.location(in: window)
        let width = window.bounds.width
        if EdgeBackPreferences.enabled {
            let screen = EdgeBackScreen.of(window), sides = EdgeBackPreferences.sides
            let left = EdgeBackPreferences.width(screen, .left), right = EdgeBackPreferences.width(screen, .right)
            if EdgeBackPolicy.direction(x: start.x, width: width, left: left, right: right, sides: sides) != nil { return nil }
            reach = (sides == .right ? 0 : min(width / 4, left))...(sides == .left ? width : width - min(width / 4, right))
        } else {
            reach = 0...width
        }
        var hit = touch.view
        while let current = hit {
            if current is UIControl { return nil }
            hit = current.superview
        }
        if let session = VideoSeek.shared.session, let web = session.web {
            guard web.window == nil || web.window?.windowScene === window.windowScene else { return nil }
            if window === main, let active = Shortcuts.browser?.active, active.web !== web { return nil }
            // Leave the system transport controls and scrubber alone.
            guard start.y > max(50, window.safeAreaInsets.top),
                  start.y < window.bounds.height - max(75, window.safeAreaInsets.bottom) else { return nil }
            self.web = web
            fullscreen = session.token
        } else {
            guard window === main, let web = Shortcuts.browser?.active?.web,
                  touch.view?.isDescendant(of: web) == true else { return nil }
            self.web = web
            fullscreen = nil
        }
    }

    var session: VideoSeek.Session? {
        let seek = VideoSeek.shared
        guard let web, let result = fullscreen == nil ? seek.inlineSession : seek.session,
              result.web === web, fullscreen == nil || fullscreen == result.token else { return nil }
        return result
    }
}

@MainActor private final class VideoHUD {
    private let label = UILabel()

    init() {
        label.textAlignment = .center
        label.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        label.textColor = .white
        label.backgroundColor = UIColor.black.withAlphaComponent(0.76)
        label.layer.cornerRadius = 14
        label.clipsToBounds = true
        label.adjustsFontSizeToFitWidth = true
        label.isUserInteractionEnabled = false
    }

    func show(_ text: String, over player: CGRect, in window: UIView) {
        if label.superview !== window { window.addSubview(label) }
        label.text = text
        label.bounds.size = CGSize(width: min(window.bounds.width - 24, max(180, player.width - 12),
                                              label.intrinsicContentSize.width + 36), height: 52)
        let edge = label.bounds.midX + 8
        label.center = CGPoint(x: min(window.bounds.width - edge, max(edge, player.midX)),
                               y: min(window.bounds.height - 34, max(34, player.midY)))
    }

    func hide() { label.removeFromSuperview() }
}

/// The iPhone's own volume, set through the slider inside the system's volume
/// control: there is no other way for an app. The slider comes a moment after
/// the control is put in a window, and asked for in the same breath it was
/// missing or switched off, so every drag fell back to the player's volume.
/// The control is therefore put in soon after launch and stays, hidden:
/// shown, it would keep the volume buttons' own HUD away, which is wanted
/// only during a drag, with Lun's level on screen.
@MainActor final class VideoVolume {
    static let shared = VideoVolume()
    /// How long a drag waits for the slider before it is the player's volume
    /// that changes (the simulator, which has no volume of its own).
    static let patience: TimeInterval = 0.5

    private let control = MPVolumeView(frame: CGRect(x: -260, y: -70, width: 220, height: 44))
    private var hiding: DispatchWorkItem?

    private init() {
        control.isUserInteractionEnabled = false
        control.accessibilityElementsHidden = true
        control.isHidden = true
    }

    /// Making the control can hold the main thread up: done once the app has
    /// settled (EdgeBackInstaller), not as a finger comes down.
    func prepare() {
        guard let window = EdgeBackMedia.mainWindow, control.window !== window else { return }
        window.addSubview(control)
    }

    func begin() {
        prepare()
        hiding?.cancel()
        control.isHidden = false
        control.layoutIfNeeded()
    }

    /// A moment later: hidden with the last change still on its way, the
    /// system would show its HUD for it.
    func end() {
        hiding?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.control.isHidden = true }
        hiding = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// Looked for each time: the control replaces its slider now and then.
    private var slider: UISlider? { Self.slider(in: control) }
    private static func slider(in view: UIView) -> UISlider? {
        if let slider = view as? UISlider { return slider }
        for child in view.subviews {
            if let slider = slider(in: child) { return slider }
        }
        return nil
    }

    /// The slider reads 0 until it has caught up with the system.
    var current: Double {
        if let slider, slider.isEnabled { return Double(slider.value) }
        return Double(AVAudioSession.sharedInstance().outputVolume)
    }

    func set(_ level: Double) -> Bool {
        guard let slider else { return false }
        slider.setValue(Float(level), animated: false)
        // Which of the two is listened to depends on the version of iOS.
        slider.sendActions(for: .valueChanged)
        slider.sendActions(for: .touchUpInside)
        return true
    }
}

/// One drag on the volume side.
@MainActor private final class VolumeDrag {
    let began = ProcessInfo.processInfo.systemUptime
    var lastStep: Int?
    /// The player's own volume wouldn't change either.
    var rejected = false
    var waiting: Bool { ProcessInfo.processInfo.systemUptime - began < VideoVolume.patience }
}

final class VideoSeekPan: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
    private var touch: VideoTouch?
    private var drag: VideoSeek.Session?
    private var direction: VideoGesture?
    private var origin = 0.0
    private var sensitivity = VideoGesture.standard
    private var volume: VolumeDrag?
    private let hud = VideoHUD()

    init() {
        super.init(target: nil, action: nil)
        maximumNumberOfTouches = 1
        delaysTouchesEnded = false
        delegate = self
        addTarget(self, action: #selector(moved))
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let hit = VideoTouch(touch, in: view) else { return false }
        if hit.fullscreen == nil { VideoSeek.shared.beginTouch() }
        self.touch = hit
        return true
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let window = view as? UIWindow, let touch, let session = touch.session else { return false }
        let player = session.inline?.offsetBy(dx: touch.start.x, dy: touch.start.y) ?? window.bounds
        let allow = Store.settings.object(forKey: VideoGesture.verticalKey) as? Bool ?? true
        // AVKit may reset translation while its own recognizers arbitrate.
        // Use the same touch-down coordinates for direction and distance.
        let point = location(in: window)
        let delta = CGPoint(x: point.x - touch.start.x, y: point.y - touch.start.y)
        guard let action = VideoGesture.direction(delta, startX: touch.start.x, player: player,
                                                  reach: touch.reach, seekable: session.timeline != nil, vertical: allow) else { return false }
        direction = action
        drag = session
        return true
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is SidebarSwipe || (other is UIPanGestureRecognizer && other.view !== view)
    }

    @objc private func moved() {
        guard let drag, let touch, let window = view as? UIWindow, let direction,
              VideoSeek.shared.current(drag), state != .cancelled else { clear(); return }
        let player = drag.inline?.offsetBy(dx: touch.start.x, dy: touch.start.y) ?? window.bounds
        let point = location(in: window)
        if direction == .seek, let timeline = drag.timeline {
            let target = timeline.target(dx: point.x - touch.start.x, width: player.width)
            if state == .ended { VideoSeek.shared.seek(target, in: drag) }
            else { hud.show(timeline.label(at: target), over: player, in: window) }
        } else {
            let brightness = direction == .brightness
            let screen = window.windowScene?.screen ?? window.screen
            if state == .began {
                let key = brightness ? VideoGesture.brightnessKey : VideoGesture.volumeKey
                sensitivity = Store.settings.double(forKey: key)
                if brightness { origin = Double(screen.brightness) }
                else {
                    volume = VolumeDrag()
                    VideoVolume.shared.begin()
                    origin = VideoVolume.shared.current
                }
            }
            func level(from origin: Double) -> Double {
                VideoGesture.level(from: origin, dy: point.y - touch.start.y,
                                   height: window.bounds.height, percent: sensitivity)
            }
            func label(_ level: Double) -> String {
                (brightness ? String(localized: "Brightness") : String(localized: "Volume"))
                    + "  " + level.formatted(.percent.precision(.fractionLength(0)))
            }
            let system = level(from: origin)
            var text = label(system)
            if brightness {
                screen.brightness = CGFloat(system)
            } else if let volume, !VideoVolume.shared.set(system), !volume.waiting {
                // No system volume to set: the player's own.
                let gain = level(from: drag.volume)
                let step = Int((gain * 100).rounded())
                text = volume.rejected ? String(localized: "Volume unavailable") : label(gain)
                if !volume.rejected, step != volume.lastStep {
                    volume.lastStep = step
                    VideoSeek.shared.setVolume(gain, in: drag) { [weak self, weak volume, weak window] accepted in
                        guard !accepted, let self, let volume, self.volume === volume, let window else { return }
                        volume.rejected = true
                        self.hud.show(String(localized: "Volume unavailable"), over: player, in: window)
                    }
                }
            }
            hud.show(text, over: player, in: window)
        }
        if state == .ended { clear() }
    }

    override func reset() {
        clear()
        super.reset()
    }

    private func clear() {
        hud.hide()
        if volume != nil { VideoVolume.shared.end() }
        volume = nil
        drag = nil
        direction = nil
        touch = nil
    }
}

final class VideoSpeedHold: UILongPressGestureRecognizer, UIGestureRecognizerDelegate {
    private var touch: VideoTouch?
    private var held: VideoSeek.Session?
    private let hud = VideoHUD()

    init() {
        super.init(target: nil, action: nil)
        minimumPressDuration = 0.35
        allowableMovement = 10
        delaysTouchesEnded = false
        delegate = self
        addTarget(self, action: #selector(pressed))
        NotificationCenter.default.addObserver(self, selector: #selector(releaseSpeed),
                                               name: UIApplication.willResignActiveNotification, object: nil)
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard Store.settings.object(forKey: VideoGesture.holdKey) as? Bool != false,
              let hit = VideoTouch(touch, in: view) else { return false }
        self.touch = hit
        return true
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let session = touch?.session, session.playing, session.timeline != nil else { return false }
        held = session
        return true
    }

    @objc private func pressed() {
        if state == .began, let held, let touch, let window = view {
            let player = held.inline?.offsetBy(dx: touch.start.x, dy: touch.start.y) ?? window.bounds
            VideoSeek.shared.boost(true, in: held) { [weak self, weak window] active in
                guard active, let self, let window, self.held?.token == held.token else { return }
                self.hud.show("▶▶  3×", over: player, in: window)
            }
        } else if state == .ended || state == .cancelled || state == .failed {
            releaseSpeed()
        }
    }

    @objc private func releaseSpeed() {
        if let held { VideoSeek.shared.boost(false, in: held) }
        held = nil
        hud.hide()
    }

    override func reset() {
        releaseSpeed()
        touch = nil
        super.reset()
    }
}
