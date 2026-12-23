import SwiftUI
import WebKit

// One tab, one web view, kept alive for as long as the tab is. Switching is a
// swap, not a reload.

enum Web {
    @MainActor static func configuration(private: Bool = false) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = `private` ? privateStore : .default()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .audio
        config.applicationNameForUserAgent = userAgentTail
        // A video's own full-screen button takes the whole screen.
        config.preferences.isElementFullscreenEnabled = true
        // A web link held is ours to show (a live peek): iOS's own preview
        // and menu stay out of the way, links only.
        config.userContentController.addUserScript(callout)
        config.userContentController.addUserScript(VideoSeek.script)
        return config
    }

    /// Put back whenever a tab's scripts are rebuilt (Shield.tune).
    @MainActor static var callout: WKUserScript {
        WKUserScript(
            source: """
            (function () {
              var s = document.createElement('style');
              // Every link to a page, written whole or as a path (/ios, ./a,
              // #top, ?q=): only other schemes (mailto:, tel:) keep the menu.
              s.textContent = 'a[href] { -webkit-touch-callout: none !important; } '
                + 'a[href*=":"]:not([href^="http:"]):not([href^="https:"]):not([href^="/"])'
                + ':not([href^="."]):not([href^="#"]):not([href^="?"]) { -webkit-touch-callout: default !important; }';
              (document.head || document.documentElement).appendChild(s);
            })();
            """,
            injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    }

    /// One cookie jar for every private tab open now, kept in memory only and
    /// let go when the last of them closes.
    @MainActor static var privateStore: WKWebsiteDataStore {
        if let kept = privateKept { return kept }
        let fresh = WKWebsiteDataStore.nonPersistent()
        privateKept = fresh
        return fresh
    }
    @MainActor private static var privateKept: WKWebsiteDataStore?
    @MainActor static func forgetPrivate() { privateKept = nil }

    /// Left alone, WKWebView names no browser at all, and sites serve it their
    /// oldest layout or a captcha. This is the tail Safari sends, with
    /// Safari's version taken from the system's: Safari's major version is
    /// iOS's from iOS 26 on, and was iOS's own before that too.
    static let userAgentTail = "\(safariVersion) Mobile/15E148 Safari/604.1"

    /// What Safari sends when the computer's version is asked for. WebKit's
    /// desktop mode keeps the phone's tail above, "Mobile" with it, and sites
    /// that look for that word went on turning Lun away as a phone.
    static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) \(safariVersion) Safari/605.1.15"

    private static let safariVersion: String = {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "Version/\(os.majorVersion).\(os.minorVersion)"
    }()
}

/// What a page's scrolling tells the pill.
enum Scrolled {
    case by(CGFloat)
    case top
    case rest
}

@MainActor
final class Tab: NSObject, ObservableObject, Identifiable {
    let id = UUID()
    /// The name its picture is kept under between launches.
    let key: String
    let web: WKWebView

    @Published private(set) var title = ""
    var visitAwaitingTitle: HistoryEntry.ID?
    @Published private(set) var address: URL?
    @Published private(set) var progress: Double = 0
    @Published private(set) var loading = false
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    /// The colour the page asks to be framed in, for the band under the
    /// status bar.
    @Published private(set) var tint: UIColor?
    /// The page's own background, for when it names no colour of its own.
    @Published private(set) var ground: UIColor?
    /// The colour of what's at the very top of the page as it shows now
    /// (its bar, its header, its banner), read as Safari does, again as the
    /// page scrolls: what goes behind the clock.
    @Published private(set) var edge: UIColor?
    private var edgeRead = Date.distantPast

    /// Behind the clock: what the page shows at its top, else the colour it
    /// names for itself, else its background. A darkened page's own
    /// colours are the light ones it was made in, so its ground stands
    /// there for all of them (Dusk.underPage).
    var behindClock: UIColor? { wakeGround ?? (duskPending || dusked ? Dusk.underPage : edge ?? tint ?? ground) }

    /// The colour of a Duo's rail beside the page: the page's own background,
    /// as Safari does there, steady as the page scrolls; not its top bar,
    /// which made a white page's rail black.
    var railColour: UIColor? { wakeGround ?? (duskPending || dusked ? Dusk.underPage : ground ?? tint) }

    /// Darkened by Lun, as its page last said (see Dusk.swift).
    @Published var dusked = false
    @Published private(set) var duskPending = false
    private var duskGeneration = 0
    var duskHTML = false

    /// Keep the previous page visible until commit. Once the new document
    /// takes over, only reveal WebKit after it has composited its own theme
    /// or the selected engine's first styles.
    func beginDuskWait(_ needed: Bool) {
        duskGeneration += 1
        dusked = false
        duskNative = nil
        duskOverride = nil
        duskPending = needed
        web.underPageBackgroundColor = needed ? Dusk.underPage : nil
        guard needed else { return }
        let generation = duskGeneration
        // A disabled script, suspended page, or document replaced by a
        // viewer must never leave the user behind a permanent cover.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.duskGeneration == generation else { return }
            self.endDuskWait()
        }
    }

    func revealDuskAfterPaint() {
        let generation = duskGeneration
        web.callAsyncJavaScript("""
            await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(() => done())));
            """, arguments: [:], in: nil, in: Dusk.world) { [weak self] result in
                guard let self, self.duskGeneration == generation, case .success = result else { return }
                self.endDuskWait()
            }
    }

    func endDuskWait() {
        guard duskPending else { return }
        duskGeneration += 1
        web.underPageBackgroundColor = dusked ? Dusk.underPage : nil
        duskPending = false
    }
    /// What the page measured: true, dark by itself; nil, not yet measured.
    var duskNative: Bool?
    /// A private tab's explicit choice only survives on this document.
    var duskOverride: Bool?
    /// The page's frames that asked whether it is darkened, to be told
    /// when that changes. Let go of with the page (see Browser's
    /// decidePolicyFor).
    var duskFrames: [WKFrameInfo] = []

    /// What the page last looked like, for walking past it and the sheet.
    @Published private(set) var snapshot: UIImage?
    /// One letter, when the tab has been pinned.
    @Published var pin: String?
    /// The pin's own name for it everywhere (the Mac's PinDef id), the page
    /// it was pinned at, and a name given to it, if any.
    var pinID: UUID?
    var pinHome: URL?
    var pinName: String?
    /// Showing the article alone, in the Reader's type.
    @Published var reading = false
    /// The site's own icon, once it has been fetched or found on disk.
    @Published var icon: UIImage?
    /// A private tab keeps nothing: no history, no icons on disk, no cookies.
    let isPrivate: Bool
    /// A page that couldn't be opened: where, and why, said plainly.
    struct Failure: Equatable {
        let url: URL
        let reason: String
    }
    @Published var failure: Failure?
    /// Tries at a page that failed on its lookup (DNSRetry.swift).
    private(set) lazy var dnsRetry = DNSRetry(tab: self)

    /// The page's text size, 1 for the site's own.
    @Published var textZoom: Double = 1
    /// When it was last the one in front, for closing tabs left alone.
    var seen = Date()
    /// The tab whose page opened this one (a link asking for a new window,
    /// a sign-in window). Only such a tab is its page's to close.
    var opener: Tab.ID?

    /// Told how the page scrolls, while a finger is on it or it is coasting.
    var scrolled: ((Scrolled) -> Void)?

    private var watch: [NSKeyValueObservation] = []
    private var lastY: CGFloat = 0
    /// A pull from the top, 0 to 1 at the distance that reloads.
    @Published private(set) var pull: CGFloat = 0
    static let pullReach: CGFloat = 80
    private var startedAtTop = false
    /// Brought back from the last launch and not shown since: it has an
    /// address, a title and a picture, and no page until it's looked at.
    private(set) var pending: URL?
    /// Restoring the existing document must not create a second history
    /// entry, particularly if its original visit has since been deleted.
    private var restoringAddress: URL?
    /// Woken and not drawn yet: its picture stays over the page until the
    /// page has something to show, so waking a tab never flashes white.
    @Published private(set) var wakeGround: UIColor?
    var waking: Bool { wakeGround != nil }
    private var wakeToken = 0

    var isBlank: Bool { address == nil }

    var label: String {
        if !title.isEmpty { return title }
        if let address { return Address.pretty(address) }
        return String(localized: "New tab")
    }

    /// The site's first letter, for where its icon will go.
    var letter: String {
        guard let address else { return "" }
        return Address.host(address).first.map { String($0).uppercased() } ?? ""
    }

    var short: String {
        address.map { Address.host($0) } ?? String(localized: "Search or enter an address")
    }

    init(
        configuration: WKWebViewConfiguration? = nil,
        isPrivate: Bool = false,
        key: String = UUID().uuidString
    ) {
        let configuration = configuration ?? Web.configuration(private: isPrivate)
        self.isPrivate = isPrivate || !configuration.websiteDataStore.isPersistent
        self.key = key
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        // Back is the window's Android-style swipe (EdgeBack.swift) while it is on.
        web.allowsBackForwardNavigationGestures = !EdgeBackPreferences.enabled
        EdgeBackMedia.register(web)
        web.configuration.userContentController.add(VideoSeek.shared, contentWorld: VideoSeek.world, name: VideoSeek.name)
        // See-through until the page has drawn: an empty web view paints
        // white, which flashed in dark mode before every first page.
        web.isOpaque = false
        // A link held is peeked by Search (Peeker), live and scrollable: the
        // page's style keeps iOS's own preview off web links. Everything
        // else held keeps iOS's menu (an image: Save to Photos, Copy).
        web.allowsLinkPreview = true
        web.isInspectable = true
        if #available(iOS 26.0, *) {
            // WebKit is told what's covered (see `cover`) and does the rest.
            web.scrollView.contentInsetAdjustmentBehavior = .never
        } else {
            web.scrollView.contentInsetAdjustmentBehavior = .always
            web.scrollView.contentInset.bottom = Metrics.pillRoom
            web.scrollView.verticalScrollIndicatorInsets.bottom = Metrics.pillRoom
        }
        web.scrollView.delegate = self
        web.isFindInteractionEnabled = true
        Shield.shared.protect(web.configuration.userContentController)
        Autoconsent.attend(web.configuration.userContentController)
        Autofill.attend(web.configuration.userContentController)
        // Pull the page down past its top to load it again: our own, not
        // UIRefreshControl, which changes the scroll view's insets and
        // left the page under the clock once it was done.

        watch = [
            web.observe(\.title, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.title = self?.web.title ?? "" }
            },
            web.observe(\.url, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self, let fresh = self.web.url,
                          fresh.absoluteString != "about:blank"
                    else { return }
                    let before = self.address
                    self.address = fresh
                    // A darkened page that moved to another address of its
                    // own is watched again for a while (see Dusk.swift).
                    if self.dusked, fresh != before, fresh.host() == before?.host() {
                        self.web.evaluateJavaScript(Dusk.again, in: nil, in: Dusk.world)
                    }
                }
            },
            web.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.progress = self.web.estimatedProgress
                    // The top's colour as soon as there's a top, not once
                    // the last ad has loaded (it took seconds).
                    if self.progress >= 0.3 { self.readEdge(force: false) }
                }
            },
            web.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.loading = self.web.isLoading
                    if !self.loading {
                        self.readGround()
                        self.readEdge()
                    }
                }
            },
            web.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.canGoBack = self?.web.canGoBack ?? false }
            },
            web.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.canGoForward = self?.web.canGoForward ?? false }
            },
            web.observe(\.fullscreenState, options: [.new]) { [weak self] web, _ in
                MainActor.assumeIsolated {
                    Shortcuts.turning = web.fullscreenState == .inFullscreen || web.fullscreenState == .enteringFullscreen
                    // The colours read while a player filled the screen
                    // were its own: the page's again.
                    guard web.fullscreenState == .notInFullscreen else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        self?.recover()
                        self?.readGround()
                        self?.readEdge()
                    }
                }
            },
            // The page's background as soon as it paints it, and whenever it
            // changes: the clock's colour follows it from the first load.
            web.observe(\.underPageBackgroundColor, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.readGround()
                    self?.readEdge(force: false)
                }
            },
            web.observe(\.themeColor, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.tint = self?.web.themeColor }
            },
        ]
    }

    /// An address typed without a scheme, as it went out with https:// in
    /// front, and the load that went for it: if that load finds no HTTPS
    /// there, it is tried once over http:// (see Address.withoutHTTPS).
    var guessed: (url: URL, load: WKNavigation)?

    @discardableResult
    func go(to url: URL) -> WKNavigation? {
        endWake()
        restoringAddress = nil
        pending = nil
        address = url
        title = ""
        guessed = nil
        return web.load(URLRequest(url: url))
    }

    /// A tab from the last launch: everything but the page.
    func restore(_ url: URL, title: String, history: Data? = nil, fromSession: Bool = false) {
        pending = url
        restoringAddress = fromSession ? url : nil
        address = url
        self.title = title
        kept = history
        snapshot = Snapshots.read(key)
    }

    /// Back and forward, as written down while a restored tab hasn't loaded.
    private var kept: Data?
    /// Its page's process went while it was out of sight: loaded again
    /// when it's shown.
    var needsReload = false

    /// Back and forward, to be written down; a tab not loaded yet keeps
    /// what it came back with. Not past a size worth keeping.
    var history: Data? {
        if pending != nil { return kept }
        guard let data = web.interactionState as? Data, data.count < 256_000 else { return nil }
        return data
    }

    /// Loads the page a restored tab has been holding a place for.
    func wake() {
        if needsReload {
            needsReload = false
            reloadAfterTermination()
        }
        guard let url = pending else { return }
        pending = nil
        // WebKit initially reports the empty view's background. The rail,
        // clock and page must all start on the saved page's paper instead.
        // Without a JPEG, keep the launch screen's paper. Resolve it now
        // so applying Lun's own appearance won't flash the opposite tone.
        let adaptive = Dusk.shared.adapts(Dusk.host(of: url))
        if adaptive, let snapshot, !Snapshots.dark(snapshot) { self.snapshot = nil }
        wakeGround = snapshot.flatMap(Snapshots.paper)
            ?? (adaptive ? Dusk.underPage : UIColor.systemBackground.resolvedColor(with: UIScreen.main.traitCollection))
        if let kept {
            self.kept = nil
            web.interactionState = kept
            // Not taken (another WebKit wrote it): the page alone.
            if web.url == nil { web.load(URLRequest(url: url)) }
        } else {
            web.load(URLRequest(url: url))
        }
    }

    /// A network progress value can precede the first painted frame by
    /// seconds. Keep the launch picture through layout and a paint, then
    /// replace it and the rail in a single update. A superseded document
    /// must never dismiss a newer one's cover.
    func revealAfterPaint() {
        guard waking else { return }
        // Switch WebKit back to opaque *under* the launch picture. Its
        // under-page colour can still be the empty view's black for a
        // couple of frames after changing isOpaque.
        web.isOpaque = true
        wakeToken += 1
        let token = wakeToken
        let reveal: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.waking, self.wakeToken == token else { return }
            self.readGround()
            self.endWake()
        }
        web.callAsyncJavaScript("""
            if (document.readyState === 'loading') {
                await new Promise(done => document.addEventListener('DOMContentLoaded', done, { once: true }));
            }
            await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(() => done())));
            """, arguments: [:], in: nil, in: .defaultClient) { result in
                if case .success = result { reveal() }
            }
        // PDF, disabled scripting or a suspended frame callback.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: reveal)
    }

    func endWake() {
        guard waking else { return }
        wakeToken += 1
        wakeGround = nil
    }

    /// What's at the top of the page, asked of the page: the first element
    /// under its top edge that has a colour of its own, from the left where
    /// logos don't sit.
    func readEdge(force: Bool = true) {
        guard !isBlank, failure == nil else { if edge != nil { edge = nil }; return }
        let now = Date()
        guard force || now.timeIntervalSince(edgeRead) > 0.15 else { return }
        edgeRead = now
        web.evaluateJavaScript(Tab.edgeScript) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let colour = (result as? String).flatMap(Tab.colour(css:))
                if colour != self.edge { self.edge = colour }
            }
        }
    }

    private static let edgeScript = """
    (function(){
      function bg(e){ while (e && e.nodeType === 1) {
        var c = getComputedStyle(e).backgroundColor;
        var m = c && c.match(/rgba?\\(([^)]+)\\)/);
        if (m) { var p = m[1].split(','); if (p.length < 4 || parseFloat(p[3]) > 0.5) return c; }
        e = e.parentElement; } return null; }
      var w = window.innerWidth, picks = [6, w / 2, w - 6], seen = {};
      for (var i = 0; i < picks.length; i++) {
        var c = bg(document.elementFromPoint(picks[i], 1));
        if (c) { seen[c] = (seen[c] || 0) + 1; if (seen[c] > 1) return c; }
      }
      return bg(document.elementFromPoint(6, 1)) || bg(document.body) || bg(document.documentElement);
    })()
    """

    /// "rgb(1, 2, 3)" or "rgba(1, 2, 3, 0.9)", as a colour.
    static func colour(css: String) -> UIColor? {
        guard let open = css.firstIndex(of: "("), let close = css.lastIndex(of: ")") else { return nil }
        let parts = css[css.index(after: open)..<close].split(separator: ",").map {
            Double($0.trimmingCharacters(in: .whitespaces)) ?? 0
        }
        guard parts.count >= 3 else { return nil }
        let alpha = parts.count > 3 ? parts[3] : 1
        guard alpha > 0.5 else { return nil }
        return UIColor(red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: 1)
    }

    /// The colour the page is painted, read once it has drawn.
    func readGround() {
        // While restoring, use the snapshot's paper until WebKit is done
        // choosing the new document's colour, even if the page is already
        // interactive and still waiting for images or third-party scripts.
        if let wakeGround, snapshot != nil, web.isLoading {
            if ground != wakeGround { ground = wakeGround }
            return
        }
        let colour = web.underPageBackgroundColor?.resolvedColor(with: web.traitCollection)
        let paper = Self.pageGround(colour, previous: wakeGround ?? ground)
        if paper != ground { ground = paper }
    }

    static func pageGround(_ colour: UIColor?, previous: UIColor?) -> UIColor? {
        guard let colour, colour.cgColor.alpha >= 0.99 else { return previous }
        return colour
    }

    func reloadAfterTermination() {
        restoringAddress = address
        web.reload()
    }

    func consumeRestoration(of url: URL) -> Bool {
        defer { restoringAddress = nil }
        return restoringAddress == url
    }

    func reload() { restoringAddress = nil; web.reload() }
    func stop() { restoringAddress = nil; endWake(); endDuskWait(); web.stopLoading() }

    private func pulled() {
        #if DEBUG
        Probe.note("pulled")
        #endif
        Feel.tick()
        if pending != nil { wake() } else { reload() }
    }
    func back() { web.goBack() }
    func forward() { web.goForward() }

    /// While typing, the live web view ends above the keyboard. Its lower
    /// edge is clear, even if the toolbar folds while the user scrolls.
    private var bars: (top: CGFloat, bottom: CGFloat, least: CGFloat, most: CGFloat)?
    var toolbarHeight: CGFloat { bars?.bottom ?? 0 }
    var aboveKeyboard = false {
        didSet {
            guard aboveKeyboard != oldValue, let bars else { return }
            cover(top: bars.top, bottom: bars.bottom, least: bars.least, most: bars.most)
        }
    }

    /// What of the page the status bar and the pill cover. From iOS 26 WebKit
    /// lays fixed and sticky elements out inside what's left, and lets the
    /// page scroll on under the covers; before, the page only learns the
    /// sizes its viewport can take (for lvh/svh), and the scroll view keeps
    /// room at the foot.
    func cover(top: CGFloat, bottom: CGFloat, least: CGFloat, most: CGFloat) {
        bars = (top, bottom, least, most)
        let bottom = aboveKeyboard ? 0 : bottom
        let least = aboveKeyboard ? 0 : least
        let most = aboveKeyboard ? 0 : most
        if #available(iOS 26.0, *) {
            let insets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
            if web.obscuredContentInsets != insets { web.obscuredContentInsets = insets }
            // As in Safari: at the top, the page starts below the clock (the
            // band), and only scrolling takes it under. Without this the
            // band was there on load and gone once the page came back up.
            if web.scrollView.contentInset.top != top {
                web.scrollView.contentInset.top = top
            }
            // And the end of the page clear of the bar: obscured insets alone
            // left the last stretch of every page under the pill, out of
            // reach. The folded bar's room, since reaching the end folds it.
            if web.scrollView.contentInset.bottom != least {
                web.scrollView.contentInset.bottom = least
            }
            web.scrollView.verticalScrollIndicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
        } else {
            let room = aboveKeyboard ? 0 : Metrics.pillRoom
            web.scrollView.contentInset.bottom = room
            web.scrollView.verticalScrollIndicatorInsets.bottom = room
        }
        let low = UIEdgeInsets(top: top, left: 0, bottom: least, right: 0)
        let high = UIEdgeInsets(top: top, left: 0, bottom: most, right: 0)
        if web.minimumViewportInset != low || web.maximumViewportInset != high {
            web.setMinimumViewportInset(low, maximumViewportInset: high)
        }
    }

    /// WebKit paints what is covered in the colour of what the page keeps
    /// fixed at that edge. A player that filled the screen was one such, and
    /// a page with nothing else fixed isn't looked at again: the foot stayed
    /// the player's black. Something fixed for a moment, not to be seen, and
    /// a cover told anew make it look.
    private func recover() {
        guard #available(iOS 26.0, *), let bars, web.fullscreenState == .notInFullscreen else { return }
        let script = """
        const e = document.createElement('div');
        e.style.cssText = 'all:initial;position:fixed;left:0;bottom:0;width:1px;height:1px;opacity:0;pointer-events:none';
        document.documentElement.appendChild(e);
        setTimeout(() => e.remove(), 1000);
        """
        web.callAsyncJavaScript(script, arguments: [:], in: nil, in: VideoSeek.world) { [weak self] _ in
            guard let self, self.web.fullscreenState == .notInFullscreen else { return }
            self.web.obscuredContentInsets = .zero
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                self.cover(top: bars.top, bottom: bars.bottom, least: bars.least, most: bars.most)
            }
        }
    }

    /// The page as it is this instant, as a view of its own: what moves in
    /// its place while it's walked or shrinks under the sheet, so the page
    /// itself is never resized and never re-lays itself out.
    /// The page as it is on screen this instant, as a bitmap: WebKit's own
    /// snapshot of what it has drawn. (A picture drawn from the view
    /// hierarchy, or a snapshot view, isn't a bitmap of a web view at all: it
    /// keeps showing the page live, at its place on screen, whatever scale
    /// or offset it is given — the card that looked "re-laid out".)
    func snap(_ done: @escaping @MainActor (UIImage?) -> Void) {
        guard !waking, !duskPending else { done(snapshot); return }
        guard !isBlank, web.window != nil, web.bounds.width > 0 else {
            done(nil)
            return
        }
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = false
        // The whole of it, the band under the clock included: left to
        // itself WebKit pictures only what isn't covered, and the card
        // came out shifted up with a sliver of the band at its edge.
        config.rect = web.bounds
        config.snapshotWidth = NSNumber(value: Double(web.bounds.width))
        web.takeSnapshot(with: config) { [weak self] taken, _ in
            MainActor.assumeIsolated {
                // Copied into pixels of its own: what WebKit hands back can
                // go on tracking the live page.
                // Over the page's own ground: what a page hasn't painted
                // (it's see-through until it draws) came out black.
                let image = taken.flatMap { Tab.copy($0, fill: self?.unpainted ?? .systemBackground) }
                // Not kept while the page is still coming in: a card of a
                // blank page in the making says less than the old picture.
                if let self, let image, self.web.isOpaque, !(self.loading && self.progress < 0.8) {
                    self.snapshot = image
                    if !self.isPrivate { Snapshots.write(image, for: self.key) }
                }
                done(image)
            }
        }
    }

    /// What's behind the page where it hasn't painted: its own colour once
    /// it has one, the app's ground before (never see-through: a picture
    /// of nothing came out black).
    var unpainted: UIColor {
        var alpha: CGFloat = 0
        if let color = web.underPageBackgroundColor?.resolvedColor(with: web.traitCollection) {
            color.getWhite(nil, alpha: &alpha)
            if alpha >= 1 { return color }
        }
        return UIColor(Palette.ground).resolvedColor(with: web.traitCollection)
    }

    /// A picture drawn into a bitmap of its own.
    private static func copy(_ image: UIImage, down: CGFloat = 0, fill: UIColor = .white) -> UIImage? {
        guard image.size.width > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        let out = UIGraphicsImageRenderer(size: image.size, format: format).image { context in
            fill.setFill()
            context.fill(CGRect(origin: .zero, size: image.size))
            image.draw(at: CGPoint(x: 0, y: down))
        }
        return out.cgImage.map { UIImage(cgImage: $0, scale: image.scale, orientation: .up) }
    }

    /// Keeps a picture of the page as it is now, for walking past it and for
    /// the next launch. Only a page on screen can be pictured; the last
    /// picture stays until then.
    /// The page as it is on screen, at once: what the screen shows, drawn
    /// in this very frame. For a motion that can't wait for WebKit's own
    /// picture, which comes a few frames later.
    func now(keepForCard: Bool = true) -> UIImage? {
        guard !isBlank, web.window != nil, web.bounds.width > 0 else { return nil }
        // A page that hasn't drawn yet is see-through (no white flash in
        // the dark, see init): pictured as it is, its card came out black.
        // Until it draws, the last picture stands, or the page's ground.
        if waking || !web.isOpaque, let snapshot { return snapshot }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        let drawn = web.isOpaque
        let ground = unpainted
        let image = UIGraphicsImageRenderer(bounds: web.bounds, format: format).image { context in
            ground.setFill()
            context.fill(web.bounds)
            if drawn { _ = web.drawHierarchy(in: web.bounds, afterScreenUpdates: false) }
        }
        // Kept for the card too, always: the page zooms into its card with
        // this picture, and a card still showing an older one (a page
        // mid-load kept its last) changed under it as the zoom handed over.
        if keepForCard { keep(image) }
        return image
    }

    /// The card's picture, as the page moving into it shows.
    func keep(_ image: UIImage) {
        snapshot = image
        if !isPrivate { Snapshots.write(image, for: key) }
    }

    func capture() {
        snap { _ in }
    }

    func close() {
        VideoSeek.shared.forget(web)
        dnsRetry.stop()
        Snapshots.remove(key)
        watch = []
        scrolled = nil
        web.scrollView.delegate = nil
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        // Off the screen for good: a closed page never shows behind the
        // tab that took its place.
        web.removeFromSuperview()
    }
}

extension Tab: UIScrollViewDelegate {
    func scrollViewWillBeginDragging(_ view: UIScrollView) {
        lastY = view.contentOffset.y
        startedAtTop = view.contentOffset.y <= -view.adjustedContentInset.top + 1
    }

    func scrollViewDidScroll(_ view: UIScrollView) {
        // How far a pull from the top has gone, for the arrow that shows it.
        let past = -view.adjustedContentInset.top - view.contentOffset.y
        let next = startedAtTop && view.isTracking ? max(0, min(1, past / Tab.pullReach)) : 0
        if abs(next - pull) > 0.01 || (next == 0) != (pull == 0) { pull = next }
        guard view.isTracking || view.isDecelerating else { return }
        // What reaches the top changes as the page moves.
        readEdge(force: false)
        let y = view.contentOffset.y
        let top = -view.adjustedContentInset.top
        let bottom = view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom
        defer { lastY = y }
        if y <= top + 1 {
            scrolled?(.top)
            return
        }
        // The bounce at the foot isn't the reader asking for anything.
        guard y < bottom else { return }
        scrolled?(.by(y - lastY))
    }

    func scrollViewDidEndDragging(_ view: UIScrollView, willDecelerate: Bool) {
        // Let go well past the top: load the page again.
        // Only a pull that began at the top: a fling back up that
        // overshoots isn't asking for anything.
        if startedAtTop, view.contentOffset.y < -view.adjustedContentInset.top - Tab.pullReach { pulled() }
        pull = 0
        if !willDecelerate { scrolled?(.rest) }
    }


    func scrollViewDidEndDecelerating(_ view: UIScrollView) {
        readGround()
        scrolled?(.rest)
    }

    func scrollViewDidScrollToTop(_ view: UIScrollView) {
        scrolled?(.top)
    }
}

/// Each tab's last picture, kept between launches so a restored tab can be
/// walked past and seen in the sheet before its page has loaded. Small JPEGs,
/// one per tab, gone when the tab is closed.
enum Snapshots {
    private static let folder = Store.folder.appendingPathComponent("snapshots", isDirectory: true)
    private static func file(_ key: String) -> URL { folder.appendingPathComponent(key + ".jpg") }

    static func read(_ key: String) -> UIImage? {
        guard let data = try? Data(contentsOf: file(key)),
              let image = UIImage(data: data, scale: UIScreen.main.scale) else { return nil }
        // A picture of a page taken before it had drawn (builds 4 and 5) is
        // black from edge to edge: no picture says more than that one.
        if blank(image) {
            remove(key)
            return nil
        }
        return image
    }

    private static func sample(_ image: UIImage, side: Int, quality: CGInterpolationQuality) -> [UInt8]? {
        guard let cg = image.cgImage else { return nil }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = quality
            context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drawn ? pixels : nil
    }

    static func dark(_ image: UIImage) -> Bool {
        guard let pixels = sample(image, side: 16, quality: .low) else { return false }
        return Dusk.dark(pixels) == true
    }

    /// Sample both margins, ignoring isolated text, pictures and the
    /// header. Older snapshots have no separate colour metadata.
    static func paper(_ image: UIImage) -> UIColor? {
        let side = 24
        guard let pixels = sample(image, side: side, quality: .none) else { return nil }
        func median(_ channel: Int) -> CGFloat {
            var values = [UInt8]()
            for row in 2..<(side - 2) {
                values.append(pixels[row * side * 4 + channel])
                values.append(pixels[((row + 1) * side - 1) * 4 + channel])
            }
            values.sort()
            return CGFloat(values[values.count / 2]) / 255
        }
        return UIColor(red: median(0), green: median(1), blue: median(2), alpha: 1)
    }

    /// Black all over, as only a page that hadn't drawn is.
    private static func blank(_ image: UIImage) -> Bool {
        guard let pixels = sample(image, side: 8, quality: .low) else { return false }
        return stride(from: 0, to: pixels.count, by: 4).allSatisfy {
            pixels[$0] < 4 && pixels[$0 + 1] < 4 && pixels[$0 + 2] < 4
        }
    }

    static func write(_ image: UIImage, for key: String) {
        let file = file(key)
        DispatchQueue.global(qos: .utility).async {
            guard let data = image.jpegData(compressionQuality: 0.7) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    static func remove(_ key: String) {
        let file = file(key)
        DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: file) }
    }

    /// Every picture whose tab is gone: left over from a launch that ended
    /// before it could clear up after itself.
    static func prune(keeping keys: Set<String>) {
        DispatchQueue.global(qos: .utility).async {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where !keys.contains(file.deletingPathExtension().lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}

#if DEBUG
/// Test runs read what happened from a file in the app's tmp folder.
enum Probe {
    static func note(_ line: String) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("probe.txt")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try? (text + line + "\n").write(to: file, atomically: true, encoding: .utf8)
    }
}
#endif
