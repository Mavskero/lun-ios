import UIKit
import WebKit

/// The distance is relative to the playhead at touch-down. One player width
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
        /// Inline players can be smaller than the window. The centre
        /// is relative to the touch, even inside a cross-origin frame.
        var inline: CGRect?
    }
    private(set) var session: Session?
    private(set) var inlineSession: Session?

    func beginTouch() { inlineSession = nil }

    func forget(_ web: WKWebView) {
        if session?.web === web { session = nil }
        if inlineSession?.web === web { inlineSession = nil }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let web = message.webView, let data = message.body as? [String: Any],
              let token = data["token"] as? String else { return }
        guard let duration = data["duration"] as? Double, let time = data["time"] as? Double,
              let timeline = VideoTimeline(duration: duration, current: time) else {
            if session?.token == token { forget(web) }
            return
        }
        var next = Session(web: web, frame: message.frameInfo, token: token, timeline: timeline)
        if let rect = data["inline"] as? [Double] {
            guard rect.count == 4, rect.allSatisfy(\.isFinite), rect[2] > 0, rect[3] > 0 else { return }
            next.inline = CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
            inlineSession = next
        } else {
            inlineSession = nil
            session = next
        }
    }

    func seek(_ target: Double, in start: Session) {
        let current = start.inline == nil ? session : inlineSession
        guard let web = start.web, current?.web === web, current?.token == start.token else { return }
        web.callAsyncJavaScript("return window.lunSeek?.(token, time)",
                                arguments: ["token": start.token, "time": target],
                                in: start.frame, in: Self.world, completionHandler: nil)
    }

    static let script = WKUserScript(source: #"""
    (() => {
      if (window.lunSeek) return;
      const bridge = webkit.messageHandlers.lunVideo;
      let video = null, token, native = null, inline = null;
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
      function available(v = video) {
        return v && v.isConnected && Number.isFinite(v.duration) && v.duration > 0 &&
          Number.isFinite(v.currentTime) && v.seekable.length > 0;
      }
      function report() {
        if (!video) return;
        bridge.postMessage(available() ? { token, duration: video.duration, time: video.currentTime } : { token });
      }
      function follow(next) {
        if (next) inline = null;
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
      // Hit-test once at touch-down in the player's own frame. This follows
      // scrolling, zoom, overlays and embeds without polling every video.
      // The window recognizer decides direction and owns the preview.
      window.lunInlineVideo = (target, x, y) => {
        inline = null;
        if (fullscreen() || native || target.closest?.('button,a,input,select,textarea,[role=button],[role=slider]')) return;
        const v = target instanceof HTMLVideoElement ? target :
          document.elementsFromPoint(x, y).find(el => el instanceof HTMLVideoElement);
        if (!available(v) || v.webkitPresentationMode === 'picture-in-picture') return;
        const r = v.getBoundingClientRect(), scale = window.visualViewport?.scale || 1;
        const controls = v.controls ? Math.min(r.height * 0.23, 44 / scale) : 0;
        if (x < r.left || x > r.right || y < r.top + controls || y > r.bottom - controls ||
            r.width * scale < 64 || r.height * scale < 48) return;
        const key = Date.now() + '-' + Math.random();
        inline = { video: v, key, src: v.currentSrc };
        bridge.postMessage({ token: key, duration: v.duration, time: v.currentTime,
          inline: [(r.left - x) * scale, (r.top - y) * scale, r.width * scale, r.height * scale] });
      };
      window.addEventListener('touchstart', e => {
        inline = null;
        if (!e.isTrusted || e.touches.length !== 1 || !document.querySelector('video')) return;
        const t = e.touches[0];
        window.lunInlineVideo(e.target, t.clientX, t.clientY);
      }, { capture: true, passive: true });
      window.addEventListener('pagehide', () => { inline = native = null; follow(null); });
      window.lunSeek = (key, time) => {
        if (!Number.isFinite(time)) return false;
        let v = video;
        if (inline?.key === key) {
          v = inline.video;
          const src = inline.src;
          inline = null;
          if (fullscreen() || native || !available(v) || src !== v.currentSrc ||
              v.webkitPresentationMode === 'picture-in-picture') return false;
        } else if (key !== token || !available() || selected() !== video) return false;
        v.currentTime = Math.max(0, Math.min(time, v.duration));
        return true;
      };
    })();
    """#, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)
}

final class VideoSeekPan: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
    private var drag: VideoSeek.Session?
    private var preview: UILabel?
    private var start: CGPoint = .zero
    private weak var inlineWeb: WKWebView?

    init() {
        super.init(target: nil, action: nil)
        maximumNumberOfTouches = 1
        delaysTouchesEnded = false
        delegate = self
        addTarget(self, action: #selector(moved))
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let window = view as? UIWindow, let main = EdgeBackMedia.mainWindow,
              window.windowScene === main.windowScene else { return false }
        start = touch.location(in: window)
        inlineWeb = nil
        if let web = VideoSeek.shared.session?.web {
            guard web.window == nil || web.window?.windowScene === window.windowScene else { return false }
            if window === main, let active = Shortcuts.browser?.active, active.web !== web { return false }
            // Leave the system transport controls and scrubber alone.
            guard start.y > max(50, window.safeAreaInsets.top),
                  start.y < window.bounds.height - max(75, window.safeAreaInsets.bottom) else { return false }
        } else {
            guard window === main, let web = Shortcuts.browser?.active?.web,
                  touch.view?.isDescendant(of: web) == true else { return false }
            VideoSeek.shared.beginTouch()
            inlineWeb = web
        }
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
        guard abs(delta.x) > abs(delta.y) * 1.6 else { return false }
        let seek = VideoSeek.shared
        guard let session = inlineWeb == nil ? seek.session : seek.inlineSession,
              inlineWeb == nil || session.web === inlineWeb else { return false }
        drag = session
        return true
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is SidebarSwipe || (other is UIPanGestureRecognizer && other.view !== view)
    }

    @objc private func moved() {
        guard let drag, let window = view else { return }
        let player = drag.inline?.offsetBy(dx: start.x, dy: start.y) ?? window.bounds
        let target = drag.timeline.target(dx: location(in: window).x - start.x, width: player.width)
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
            label.bounds.size = CGSize(width: min(window.bounds.width - 24, max(180, player.width - 12),
                                                  label.intrinsicContentSize.width + 36), height: 52)
            let edge = label.bounds.midX + 8
            label.center = CGPoint(x: min(window.bounds.width - edge, max(edge, player.midX)),
                                   y: min(window.bounds.height - 34, max(34, player.midY)))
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
        inlineWeb = nil
    }
}
