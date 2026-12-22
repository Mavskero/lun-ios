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
        let timeline: VideoTimeline?
        let playing: Bool
        let volume: Double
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
        guard let playing = data["playing"] as? Bool else {
            if session?.web === web, session?.token == token { session = nil }
            if inlineSession?.web === web, inlineSession?.token == token { inlineSession = nil }
            return
        }
        let timeline = VideoTimeline(duration: data["duration"] as? Double ?? 0,
                                     current: data["time"] as? Double ?? .nan)
        var next = Session(web: web, frame: message.frameInfo, token: token, timeline: timeline, playing: playing,
                           volume: data["volume"] as? Double ?? 1)
        if let rect = data["inline"] as? [Double] {
            guard rect.count == 4, rect.allSatisfy(\.isFinite), rect[2] > 0, rect[3] > 0 else { return }
            next.inline = CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
            inlineSession = next
        } else {
            inlineSession = nil
            session = next
        }
    }

    func current(_ start: Session) -> Bool {
        let current = start.inline == nil ? session : inlineSession
        return start.web != nil && current?.web === start.web && current?.token == start.token
    }

    func seek(_ target: Double, in start: Session) {
        guard start.timeline != nil, let web = start.web, current(start) else { return }
        web.callAsyncJavaScript("return window.lunSeek?.(token, time)",
                                arguments: ["token": start.token, "time": target],
                                in: start.frame, in: Self.world, completionHandler: nil)
    }

    /// A stop always goes to the original frame, even after the next touch
    /// or a tab switch has replaced the hit-test result.
    func boost(_ on: Bool, in start: Session, done: ((Bool) -> Void)? = nil) {
        guard let web = start.web, !on || current(start) else { done?(false); return }
        web.callAsyncJavaScript("return window.lunBoost?.(token, enabled)",
                                arguments: ["token": start.token, "enabled": on],
                                in: start.frame, in: Self.world) { result in
            done?((try? result.get()) as? Bool == true)
        }
    }

    /// Some output routes have no adjustable system volume. Only report
    /// success when the video actually accepts the requested gain.
    func setVolume(_ value: Double, in start: Session, done: @escaping (Bool) -> Void) {
        guard let web = start.web, current(start) else { done(false); return }
        web.callAsyncJavaScript("return window.lunVolume?.(token, value)",
                                arguments: ["token": start.token, "value": value],
                                in: start.frame, in: Self.world) { result in
            done((try? result.get()) as? Bool == true)
        }
    }

    static let script = WKUserScript(source: #"""
    (() => {
      if (window.lunSeek) return;
      const bridge = webkit.messageHandlers.lunVideo;
      let video = null, token, native = null, inline = null, held = null;
      const events = ['loadedmetadata', 'durationchange', 'timeupdate', 'seeking', 'seeked', 'progress', 'emptied', 'play', 'pause'];
      const fullscreen = () => document.fullscreenElement || document.webkitFullscreenElement;
      function selected() {
        if (native?.isConnected) return native;
        const root = fullscreen();
        if (!root) return null;
        if (root instanceof HTMLVideoElement) return root;
        const candidates = [...root.querySelectorAll('video')].filter(v => v.clientWidth && v.clientHeight);
        return candidates.find(v => !v.paused) || candidates[0] || null;
      }
      function seekable(v) {
        return v && v.isConnected && Number.isFinite(v.duration) && v.duration > 0 &&
          Number.isFinite(v.currentTime) && v.seekable.length > 0;
      }
      function available(v) {
        return v && v.isConnected && !v.error && (seekable(v) || v.readyState >= 1);
      }
      function status(v, key) {
        const data = { token: key, playing: !v.paused && !v.ended, volume: v.volume };
        if (seekable(v)) { data.duration = v.duration; data.time = v.currentTime; }
        return data;
      }
      function report() {
        if (!video) return;
        bridge.postMessage(available(video) ? status(video, token) : { token });
      }
      function follow(next) {
        if (next) inline = null;
        if (video === next) return;
        release();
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
        bridge.postMessage({ ...status(v, key),
          inline: [(r.left - x) * scale, (r.top - y) * scale, r.width * scale, r.height * scale] });
      };
      window.addEventListener('touchstart', e => {
        inline = null;
        if (!e.isTrusted || e.touches.length !== 1 || !document.querySelector('video')) return;
        const t = e.touches[0];
        window.lunInlineVideo(e.target, t.clientX, t.clientY);
      }, { capture: true, passive: true });
      function player(key) {
        if (inline?.key === key) {
          const v = inline.video;
          if (!fullscreen() && !native && available(v) && inline.src === v.currentSrc &&
              v.webkitPresentationMode !== 'picture-in-picture') return v;
        } else if (key === token && available(video) && selected() === video) return video;
        return null;
      }
      const endEvents = ['pause', 'ended', 'emptied', 'abort', 'error', 'webkitpresentationmodechanged'];
      function release() {
        if (!held) return;
        const { v, rate } = held;
        held = null;
        endEvents.forEach(e => v.removeEventListener(e, release));
        // Don't overwrite a new rate selected by the site's own controls.
        if (v.playbackRate === 3) v.playbackRate = rate;
      }
      window.addEventListener('pagehide', () => { release(); inline = native = null; follow(null); });
      document.addEventListener('visibilitychange', () => { if (document.hidden) release(); });
      window.lunBoost = (key, enabled) => {
        if (!enabled) {
          if (key !== held?.key) return false;
          release();
          return true;
        }
        const v = player(key);
        if (!v || v.paused || v.ended || !Number.isFinite(v.duration)) return false;
        if (held?.key === key) return true;
        release();
        const rate = v.playbackRate;
        try { v.playbackRate = 3; } catch (_) { return false; }
        if (v.playbackRate !== 3) { v.playbackRate = rate; return false; }
        held = { v, rate, key };
        endEvents.forEach(e => v.addEventListener(e, release));
        return true;
      };
      window.lunVolume = (key, value) => {
        const v = player(key);
        if (!v || !Number.isFinite(value)) return false;
        try { v.volume = Math.max(0, Math.min(1, value)); } catch (_) { return false; }
        return Math.abs(v.volume - value) < 0.001;
      };
      window.lunSeek = (key, time) => {
        const v = player(key);
        if (!Number.isFinite(time) || !seekable(v)) return false;
        if (inline?.key === key) inline = null;
        v.currentTime = Math.max(0, Math.min(time, v.duration));
        return true;
      };
    })();
    """#, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)
}
