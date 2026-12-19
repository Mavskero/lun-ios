import UIKit
import WebKit

/// The distance is relative to the playhead at touch-down. One screen
/// spans the full duration, independent of playback speed and video length.
struct VideoTimeline: Equatable {
    let duration: Double
    let start: Double

    init?(duration: Double, current: Double) {
        guard duration.isFinite, duration > 0, current.isFinite else { return nil }
        self.duration = duration
        start = min(duration, max(0, current))
    }

    func target(dx: CGFloat, width: CGFloat) -> Double {
        guard width.isFinite, width > 0, dx.isFinite else { return start }
        return min(duration, max(0, start + Double(dx / width) * duration))
    }

    func label(at time: Double) -> String {
        let arrow = time >= start ? "▶▶" : "◀◀"
        return "\(arrow)  \(Self.clock(time)) / \(Self.clock(duration))   \(Int((time / duration * 100).rounded()))%"
    }

    private static func clock(_ time: Double) -> String {
        let seconds = Int(min(time, Double(Int32.max)))
        let hours = seconds / 3600
        let rest = String(format: "%02d:%02d", seconds / 60 % 60, seconds % 60)
        return hours > 0 ? "\(hours):" + rest : rest
    }
}

/// WebKit presents native video over the web view, sometimes in a second
/// window. Track the actual video in its own frame and handle the drag in
/// the window receiving touches. The page never sees the message handler.
@MainActor
final class VideoSeek: NSObject, WKScriptMessageHandler {
    static let shared = VideoSeek()
    static let world = WKContentWorld.world(name: "Lun Fullscreen Video")
    static let name = "lunVideo"

    struct Session {
        weak var web: WKWebView?
        let frame: WKFrameInfo
        let token: String
        let timeline: VideoTimeline
    }
    private(set) var session: Session?

    func forget(_ web: WKWebView) {
        if session?.web === web { session = nil }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let web = message.webView, let data = message.body as? [String: Any],
              let token = data["token"] as? String else { return }
        guard let duration = data["duration"] as? Double, let time = data["time"] as? Double,
              let timeline = VideoTimeline(duration: duration, current: time) else {
            if session?.token == token { forget(web) }
            return
        }
        session = Session(web: web, frame: message.frameInfo, token: token, timeline: timeline)
    }

    func seek(_ target: Double, in start: Session) {
        guard let web = start.web, session?.web === web, session?.token == start.token else { return }
        web.callAsyncJavaScript("return window.lunSeek?.(token, time)",
                                arguments: ["token": start.token, "time": target],
                                in: start.frame, in: Self.world, completionHandler: nil)
    }

    static let script = WKUserScript(source: #"""
    (() => {
      if (window.lunSeek) return;
      const bridge = webkit.messageHandlers.lunVideo;
      let video = null, token, native = null;
      const events = ['loadedmetadata', 'durationchange', 'timeupdate', 'seeking', 'seeked', 'progress', 'emptied'];
      const fullscreen = () => document.fullscreenElement || document.webkitFullscreenElement;
      function selected() {
        if (native?.isConnected) return native;
        const root = fullscreen();
        if (!root) return null;
        if (root instanceof HTMLVideoElement) return root;
        const candidates = [...root.querySelectorAll('video')].filter(v => v.clientWidth && v.clientHeight);
        return candidates.find(v => !v.paused) || candidates[0] || null;
      }
      function available() {
        return video && video.isConnected && Number.isFinite(video.duration) && video.duration > 0 &&
          Number.isFinite(video.currentTime) && video.seekable.length > 0;
      }
      function report() {
        if (!video) return;
        bridge.postMessage(available() ? { token, duration: video.duration, time: video.currentTime } : { token });
      }
      function follow(next) {
        if (video === next) return;
        if (video) {
          events.forEach(e => video.removeEventListener(e, report));
          bridge.postMessage({ token });
        }
        video = next;
        if (!video) return;
        token = Date.now() + '-' + Math.random();
        events.forEach(e => video.addEventListener(e, report));
        report();
      }
      function changed(event) {
        const v = event.target;
        if (v instanceof HTMLVideoElement) {
          if (event.type === 'webkitbeginfullscreen' ||
              (event.type === 'webkitpresentationmodechanged' && v.webkitPresentationMode === 'fullscreen')) native = v;
          else if (v === native && event.type !== 'play') native = null;
        }
        follow(selected());
      }
      for (const event of ['webkitbeginfullscreen', 'webkitendfullscreen', 'webkitpresentationmodechanged',
                           'fullscreenchange', 'webkitfullscreenchange', 'play']) {
        document.addEventListener(event, changed, true);
      }
      window.addEventListener('pagehide', () => { native = null; follow(null); });
      window.lunSeek = (key, time) => {
        if (key !== token || !available() || selected() !== video || !Number.isFinite(time)) return false;
        video.currentTime = Math.max(0, Math.min(time, video.duration));
        return true;
      };
    })();
    """#, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)
}

final class VideoSeekPan: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
    private var drag: VideoSeek.Session?
    private var preview: UILabel?
    private var start: CGPoint = .zero

    init() {
        super.init(target: nil, action: nil)
        maximumNumberOfTouches = 1
        delaysTouchesEnded = false
        delegate = self
        addTarget(self, action: #selector(moved))
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let window = view as? UIWindow, let web = VideoSeek.shared.session?.web,
              let main = EdgeBackMedia.mainWindow, window.windowScene === main.windowScene,
              web.window == nil || web.window?.windowScene === window.windowScene else { return false }
        if window === main, let active = Shortcuts.browser?.active, active.web !== web { return false }
        start = touch.location(in: window)
        // Leave the system transport controls, scrubber and Back strips alone.
        guard start.y > max(50, window.safeAreaInsets.top),
              start.y < window.bounds.height - max(75, window.safeAreaInsets.bottom) else { return false }
        if EdgeBackPreferences.enabled {
            let screen = EdgeBackScreen.of(window)
            if EdgeBackPolicy.direction(x: start.x, width: window.bounds.width,
                                        left: EdgeBackPreferences.width(screen, .left),
                                        right: EdgeBackPreferences.width(screen, .right),
                                        sides: EdgeBackPreferences.sides) != nil { return false }
        }
        var view = touch.view
        while let current = view {
            if current is UIControl { return false }
            view = current.superview
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        let delta = translation(in: view)
        guard abs(delta.x) > abs(delta.y) * 1.6, let session = VideoSeek.shared.session else { return false }
        drag = session
        return true
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer && other.view !== view
    }

    @objc private func moved() {
        guard let drag, let window = view else { return }
        let target = drag.timeline.target(dx: location(in: window).x - start.x, width: window.bounds.width)
        if state == .began || state == .changed {
            let label = preview ?? UILabel()
            if preview == nil {
                label.textAlignment = .center
                label.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
                label.textColor = .white
                label.backgroundColor = UIColor.black.withAlphaComponent(0.76)
                label.layer.cornerRadius = 14
                label.clipsToBounds = true
                label.adjustsFontSizeToFitWidth = true
                label.isUserInteractionEnabled = false
                window.addSubview(label)
                preview = label
            }
            label.text = drag.timeline.label(at: target)
            label.bounds.size = CGSize(width: min(window.bounds.width - 24, label.intrinsicContentSize.width + 36), height: 52)
            label.center = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
        } else {
            if state == .ended { VideoSeek.shared.seek(target, in: drag) }
            clear()
        }
    }

    override func reset() {
        clear()
        super.reset()
    }

    private func clear() {
        preview?.removeFromSuperview()
        preview = nil
        drag = nil
    }
}
