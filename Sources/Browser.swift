import SwiftUI
import WebKit
import Combine

// Everything the app knows: which tabs exist, which one is showing, and what is
// summoned over it.

@MainActor
final class Browser: NSObject, ObservableObject {
    @Published private(set) var tabs: [Tab] = []
    @Published private(set) var activeID: Tab.ID? {
        didSet {
            // Another tab in front: the new tab is no longer closed back to
            // the tab it was made from (see close).
            if madeFrom?.tab != activeID { madeFrom = nil }
            // In front now: a try at a site that couldn't be found, waiting
            // for that, goes (DNSRetry).
            if activeID != oldValue { active?.dnsRetry.shown() }
        }
    }
    /// The new tab in front and the tab it was made from, until another tab
    /// is looked at.
    private var madeFrom: (tab: Tab.ID, from: Tab.ID)?

    @Published var editing = false {
        didSet {
            Keyboard.fieldUp = editing
            // The keyboard leaves the moment the field is put away, not when
            // the field's own exit has finished animating: until then the
            // field would still be first responder, and the keyboard would
            // wait for it.
            if oldValue, !editing {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                NotificationCenter.default.post(name: Keyboard.release, object: nil)
            }
        }
    }
    @Published var typed = "" { didSet { guess() } }
    @Published private(set) var offers: [Suggestion] = []
    @Published private(set) var ending: String?
    /// Asked for the sheet of every tab. The sheet's own position belongs to
    /// the gesture that moves it; this only says where it should end up.
    @Published var showingTabs = false {
        didSet {
            if showingTabs && !oldValue { chrome.unfold(animated: true) }
        }
    }
    enum TabGroup {
        case tabs, privateTabs, bookmarks, history

        var showsTabs: Bool { self == .tabs || self == .privateTabs }
    }
    @Published var tabGroup: TabGroup = .tabs
    var privateView: Bool {
        get { tabGroup == .privateTabs }
        set { tabGroup = newValue ? .privateTabs : .tabs }
    }
    /// The pill held: the page's own menu.
    @Published var holding = false
    /// Tabs held on a page: its menu is up (TabsMenu).
    @Published var tabsMenu = false
    /// The system's find bar is up; the pill steps aside for it.
    @Published var finding = false
    @Published var settings = false
    /// The bookmarks, and the other devices' tabs.
    @Published var showingBookmarks = false
    @Published var showingDownloads = false
    @Published var showingOthers = false
    /// "This site", out of the page's menu.
    @Published var siteSheet = false
    /// Hide Elements: the page in front is being picked from (Site.swift).
    @Published var zapping: Zapping?
    /// The screen has room for the sidebar (Shell), whether or not it shows.
    @Published var roomy = false
    /// How far an iPad window's own buttons reach in from its top leading
    /// corner (WindowControls); 0 with none there.
    @Published var controls: CGFloat = 0
    /// What a private tab took off its pages: for that tab only, never
    /// written down.
    var passingVeils: [UUID: [Veil]] = [:]
    /// The hidden thing shown again, outlined, from This site's list.
    @Published var peekedVeil: String?
    /// Held the count: close every tab?
    @Published var askingCloseAll = false
    /// Private tabs behind Face ID until it's given.
    @Published var locked = false
    /// What the search engine proposes for the words typed, when asked to.
    @Published private(set) var searches: [Suggestion] = []
    private var asking: URLSessionDataTask?
    /// Pages closed lately, newest first, to bring back.
    @Published private(set) var closed: [Session.Entry] = []
    private var findWatch: NSObjectProtocol?
    /// Bumped each time typing starts from words of ours (`typed`, or none):
    /// the field takes them and the caret, even if it was already up, with
    /// other words in it or the keyboard put away.
    @Published private(set) var caretAsked = 0
    /// Bumped when what was typed can't be anywhere. The field shivers.
    @Published private(set) var refusals = 0
    /// A word over the pill, and gone: the Mac's toasts.
    @Published private(set) var toast: String?
    private var toastTimer: DispatchWorkItem?

    let history = History()
    /// How far the pill is folded. Its own object, so that a page scrolling
    /// redraws the pill and nothing else.
    let chrome = Chrome()
    /// The screen's safe area, for telling each page how much of it the
    /// status bar and the pill cover.
    var safe = EdgeInsets() { didSet { if safe != oldValue { cover(); rail = topBar ? Rail() : Rail.of(safe) } } }
    /// Safari's toolbar and row of tabs along the top (TopBar.swift): no
    /// pill at the foot to make room for, and no rail beside the page.
    @Published var topBar = false {
        didSet {
            guard topBar != oldValue else { return }
            rail = topBar ? Rail() : Rail.of(safe)
            cover()
        }
    }
    /// The column beside the camera, where the Duo's screens have one.
    @Published private(set) var rail = Rail() {
        didSet {
            if !rail.on, tabGroup == .bookmarks { privateView = active?.isPrivate ?? false }
        }
    }

    private var bag = Set<AnyCancellable>()
    private var saving = false

    var active: Tab? { tabs.first { $0.id == activeID } }
    var activeIndex: Int? { tabs.firstIndex { $0.id == activeID } }
    var completed: String { typed + (ending ?? "") }
    /// An address typed into the field, by the tab it was sent to, until
    /// that tab's page has come in (see didFinish).
    private var typedTo: [UUID: (url: URL, at: Date)] = [:]
    var pinnedCount: Int { tabs.filter { $0.pin != nil }.count }

    /// The page either side of this one, as walking the pill reaches them.
    func neighbour(_ step: Int) -> Tab? {
        guard let here = activeIndex else { return nil }
        let there = here + step
        return tabs.indices.contains(there) ? tabs[there] : nil
    }

    override init() {
        super.init()
        defer {
            offering = Offering(self, prefs: .shared)
            Sync.shared.browser = self
            if Prefs.shared.sync { Sync.shared.start() }
        }
        Shield.shared.compile()
        Lists.shared.start()
        // Dark pages (see Dusk.swift), turned on or off or switched for a
        // site: every tab's next page, and the page each is showing now.
        Dusk.shared.$revision
            .dropFirst()
            .sink { [weak self] _ in
                // Published before it is set; the pages read the set one.
                DispatchQueue.main.async { self?.redusk() }
            }
            .store(in: &bag)
        // And Lun going dark or light. A moment later: a page that has a
        // dark look of its own is drawn in it first, and is seen to be dark.
        Dusk.shared.$dark
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.redusk() }
            }
            .store(in: &bag)
        chrome.moved = { [weak self] in
            guard let self, !self.topBar, let tab = self.active else { return }
            self.cover(tab)
        }
        Favicons.shared.arrived = { [weak self] key, image in
            for tab in self?.tabs ?? [] where tab.address.flatMap(Favicons.key) == key {
                tab.icon = image
            }
        }
        // Whichever tab comes to the front loads, if it hasn't yet: one
        // brought back from yesterday, or a pin from another device.
        $activeID
            .removeDuplicates()
            .sink { [weak self] id in self?.tabs.first { $0.id == id }?.wake() }
            .store(in: &bag)
        let saved = Session.read()
        guard !saved.tabs.isEmpty else {
            adopt(Tab())
            // Not under the welcome: the keyboard came up over it with no
            // field in sight. The welcome opens the field when it's done.
            editing = Prefs.shared.welcomed
            return
        }
        // Every tab comes back with its address, title and picture, and
        // none loads until it's shown: the one in front now, the rest when
        // they're reached. Nine tabs from yesterday cost nothing today.
        // Tabs left alone longer than asked are closed on the way in;
        // pinned ones never.
        let limit = Prefs.shared.autoClose.interval
        for entry in saved.tabs {
            guard let url = URL(string: entry.url) else { continue }
            if let limit, entry.pin == nil, let seen = entry.seen, Date().timeIntervalSince(seen) > limit {
                Snapshots.remove(entry.key ?? "")
                continue
            }
            let tab = Tab(key: entry.key ?? UUID().uuidString)
            prepare(tab)
            tab.pin = entry.pin
            tab.pinID = entry.pinID
            tab.pinHome = entry.home.flatMap(URL.init(string:))
            tab.pinName = entry.pinName
            tab.seen = entry.seen ?? Date()
            tab.restore(url, title: entry.title, history: entry.history, fromSession: true)
            if tab.icon == nil { Favicons.shared.prefetch(url) }
            tabs.append(tab)
        }
        closed = Session.readClosed()
        if tabs.isEmpty || saved.active < 0 {
            // Left on a new tab (or a private one): back on a new tab.
            let fresh = Tab()
            prepare(fresh)
            tabs.append(fresh)
            activeID = fresh.id
            editing = Prefs.shared.welcomed
        } else {
            activeID = tabs[min(max(0, saved.active), tabs.count - 1)].id
        }
        active?.wake()
        Snapshots.prune(keeping: Set(tabs.map(\.key)))
    }

    /// The page offered to one's own Mac, while Handoff is on.
    private(set) var offering: Offering?

    /// The app going to the background: the page in front is pictured, so it
    /// is what comes back first next time.
    func rest() {
        history.flushIfNeeded()
        active?.capture()
        remember(now: true)
    }

    // MARK: - tabs

    func newTab(private: Bool = false) {
        defer {
            // The tabs shown are the new one's kind, even when it was the
            // empty tab already in front.
            if privateView != `private` { privateView = `private` }
            caretAsked += 1
        }
        // Already on an empty new tab: that one, not another beside it.
        if let here = active, here.isBlank, here.pin == nil, here.isPrivate == `private` {
            chrome.unfold(animated: false)
            typed = ""
            editing = true
            showingTabs = false
            return
        }
        // From the tabs, the page in front is hidden under its picture:
        // pictured again it would come out blank.
        if !showingTabs { active?.capture() }
        let from = active?.id
        let tab = `private`
            ? Tab(configuration: Web.configuration(private: true), isPrivate: true)
            : Tab()
        adopt(tab)
        activeID = tab.id
        madeFrom = from.map { (tab.id, $0) }
        chrome.unfold(animated: false)
        typed = ""
        editing = true
        showingTabs = false
    }

    /// A link from another app.
    func open(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return }
        if let active, active.isBlank {
            active.go(to: url)
        } else {
            active?.capture()
            let tab = Tab()
            adopt(tab)
            activeID = tab.id
            tab.go(to: url)
        }
        editing = false
        showingTabs = false
        holding = false
        chrome.unfold(animated: false)
        remember()
    }

    func openFromHistory(_ url: URL, privately: Bool) {
        if let active, active.isBlank, active.isPrivate == privately {
            open(url)
        } else {
            open(url, private: privately, behind: false)
            editing = false
            showingTabs = false
        }
    }

    func deleteHistory(_ ids: Set<HistoryEntry.ID>) {
        let removed = Set(history.entries.lazy.filter { ids.contains($0.id) }.map { $0.url.absoluteString })
        history.remove(ids)
        let forgotten = removed.subtracting(history.entries.lazy.map { $0.url.absoluteString })
        if closed.contains(where: { forgotten.contains($0.url) }) {
            closed.removeAll { forgotten.contains($0.url) }
            Session.writeClosed(closed)
        }
    }

    func select(_ tab: Tab) {
        // Picked from the tabs: the page was pictured as it went into its
        // card, and is hidden under that picture now, so pictured again it
        // would come out blank.
        let fromTabs = showingTabs
        showingTabs = false
        guard tab.id != activeID else { return }
        if !fromTabs { active?.capture() }
        tab.seen = Date()
        activeID = tab.id
        editing = false
        chrome.unfold(animated: false)
        remember()
    }

    func close(_ tab: Tab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        // A pinned tab is put down, not closed: the letter keeps its place.
        if tab.pin != nil {
            tab.close()
            let fresh = Tab()
            prepare(fresh)
            fresh.pin = tab.pin
            fresh.pinID = tab.pinID
            fresh.pinHome = tab.pinHome
            fresh.pinName = tab.pinName
            // Back to the page it was pinned at, as a pin in Arc goes home.
            if let url = tab.pinHome ?? tab.address { fresh.go(to: url) }
            tabs[index] = fresh
            if activeID == tab.id { activeID = fresh.id }
            remember()
            return
        }
        bury(tab)
        tab.close()
        tabs.remove(at: index)
        // The last private tab gone: its cookie jar goes with it.
        if tab.isPrivate, !tabs.contains(where: \.isPrivate) { Web.forgetPrivate() }
        if tabs.isEmpty {
            activeID = nil
            newTab()
            return
        }
        if activeID == tab.id {
            let from = madeFrom.flatMap { $0.tab == tab.id ? $0.from : nil }
            activeID = Browser.front(afterClosing: index, among: tabs.map(\.id), madeFrom: from)
        }
        if !tabs.contains(where: \.isPrivate) { locked = false }
        remember()
    }

    /// The tab that comes to the front when the one in front is closed:
    /// `rest` is what is left, `index` where the closed one stood. A new tab
    /// closed before any other was looked at, empty or not, goes back to the
    /// tab it was made from while that one is still open: that is where you
    /// were, and the new tab stood at the end of the row, beside a tab you
    /// weren't on (the Mac's ⌘T over a pin, then ⌘W). Any other tab closed
    /// gives its place to the next one, or to the one before at the end.
    static func front(afterClosing index: Int, among rest: [Tab.ID], madeFrom: Tab.ID?) -> Tab.ID? {
        if let madeFrom, rest.contains(madeFrom) { return madeFrom }
        guard !rest.isEmpty else { return nil }
        return rest[min(max(0, index), rest.count - 1)]
    }

    /// A closed page, kept to be brought back. Never a private one.
    private func bury(_ tab: Tab) {
        guard !tab.isPrivate, let url = tab.address, url.scheme?.hasPrefix("http") == true else { return }
        closed.insert(Session.Entry(url: url.absoluteString, title: tab.title, pin: nil, key: nil), at: 0)
        if closed.count > 20 { closed.removeLast(closed.count - 20) }
        Session.writeClosed(closed)
    }

    /// The last page closed, or the one picked, open again in front.
    func reopen(_ entry: Session.Entry? = nil) {
        guard let entry = entry ?? closed.first, let url = URL(string: entry.url) else {
            say(String(localized: "Nothing to reopen"))
            return
        }
        closed.removeAll { $0.url == entry.url && $0.title == entry.title }
        Session.writeClosed(closed)
        // An empty tab in front takes it; otherwise it comes back beside it.
        if let here = active, here.isBlank, !here.isPrivate {
            here.go(to: url)
        } else {
            active?.capture()
            let tab = Tab()
            prepare(tab)
            let here = activeIndex.map { $0 + 1 } ?? tabs.count
            tabs.insert(tab, at: min(here, tabs.count))
            tab.go(to: url)
            activeID = tab.id
        }
        editing = false
        showingTabs = false
        chrome.unfold(animated: false)
        remember()
    }

    /// The list of closed pages, gone with the history.
    func forgetClosed() {
        closed = []
        Session.writeClosed([])
    }

    /// Every tab but the pinned ones.
    func closeAll() {
        let going = tabs.filter { $0.pin == nil }
        for tab in going.reversed() { bury(tab) }
        for tab in going { tab.close() }
        tabs.removeAll { $0.pin == nil }
        Web.forgetPrivate()
        locked = false
        activeID = nil
        newTab()
        remember()
    }

    /// A tab dragged to another place among the others.
    /// The tab in front, picked from the tabs by a drag that's still under
    /// way: the tabs stay, for now.
    func hold(_ tab: Tab) {
        guard tab.id != activeID else { return }
        tab.seen = Date()
        activeID = tab.id
        editing = false
        chrome.unfold(animated: false)
        remember()
    }

    func move(_ tab: Tab, before target: Tab) {
        guard tab.id != target.id,
              let from = tabs.firstIndex(where: { $0.id == tab.id }),
              let to = tabs.firstIndex(where: { $0.id == target.id }),
              (tab.pin == nil) == (target.pin == nil)
        else { return }
        tabs.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        remember()
    }

    func pin(_ tab: Tab) {
        // The sheet lists pins from the tabs; a pin set or taken off is a
        // change to the list even when no tab moves.
        objectWillChange.send()
        guard tab.pin == nil else {
            tab.pin = nil
            tab.pinID = nil
            tab.pinHome = nil
            tab.pinName = nil
            remember()
            return
        }
        let host = tab.address.map { Address.host($0) } ?? ""
        tab.pinID = UUID()
        tab.pinHome = tab.address
        tab.pin = host.first.map { String($0).uppercased() } ?? "•"
        if let here = tabs.firstIndex(where: { $0.id == tab.id }) {
            let home = max(0, pinnedCount - 1)
            if here != home {
                tabs.move(fromOffsets: IndexSet(integer: here), toOffset: home > here ? home + 1 : home)
            }
        }
        remember()
    }

    /// A tab made elsewhere (a pin from iCloud), ready to be put in.
    func bring(_ tab: Tab) { prepare(tab) }

    /// The tabs in a new order, from iCloud's pins.
    func setTabs(_ next: [Tab]) {
        for tab in tabs where !next.contains(tab) { tab.close() }
        tabs = next
        if !tabs.contains(where: { $0.id == activeID }) { activeID = tabs.first?.id }
    }

    private func adopt(_ tab: Tab) {
        prepare(tab)
        tabs.append(tab)
        if activeID == nil { activeID = tab.id }
    }

    /// Tells every page what the status bar and the pill cover, so a page's
    /// fixed bar or button at the bottom sits above the pill, as it does
    /// above Safari's, while the page itself still runs under it.
    func cover() {
        for tab in tabs { cover(tab) }
    }

    private func cover(_ tab: Tab) {
        if topBar {
            // The bars are above the page, not over it: only the home bar.
            tab.cover(top: 0, bottom: safe.bottom, least: safe.bottom, most: safe.bottom)
            return
        }
        guard safe.bottom > 0 || safe.top > 0 else { return }
        let foot = Metrics.foot(safe.bottom)
        let least = Metrics.footFolded(safe.bottom)
        // As in Safari: what the bar covers follows the bar as it folds, so
        // a page's fixed button at the bottom goes down with it.
        let now = foot - (foot - least) * chrome.cover
        tab.cover(top: safe.top, bottom: now, least: least, most: foot)
    }

    private func prepare(_ tab: Tab) {
        tab.web.navigationDelegate = self
        tab.web.uiDelegate = self
        tab.dnsRetry.sight = { [weak self] tab in
            self?.activeID == tab.id && UIApplication.shared.applicationState != .background
        }
        if !tab.web.gestureRecognizers.orEmpty.contains(where: { $0 is Peeker }) {
            tab.web.addGestureRecognizer(Peeker { [weak self, weak tab] url in
                guard let self, let tab, self.peek == nil, self.zapping == nil, self.tabs.contains(tab) else { return }
                self.peek(url, from: tab)
            })
        }
        let controller = tab.web.configuration.userContentController
        controller.removeScriptMessageHandler(forName: Zap.handler)
        controller.add(ZapRelay(self), name: Zap.handler)
        controller.removeScriptMessageHandler(forName: DuskRelay.name, contentWorld: Dusk.world)
        controller.add(DuskRelay(self), contentWorld: Dusk.world, name: DuskRelay.name)
        cover(tab)
        tab.scrolled = { [weak self, weak tab] event in
            guard let self, let tab, tab.id == self.activeID, !self.showingTabs, !self.editing else { return }
            self.chrome.follow(event)
        }
        tab.$address
            .removeDuplicates { $0.flatMap(Favicons.key) == $1.flatMap(Favicons.key) }
            .sink { [weak tab] url in
                // Another site: its own icon if one is known, its letter if not.
                tab?.icon = url.flatMap { Favicons.shared.cached($0) }
            }
            .store(in: &bag)
        tab.$address
            .dropFirst()
            .sink { [weak self] _ in self?.remember() }
            .store(in: &bag)
        tab.$title
            .dropFirst()
            .sink { [weak self, weak tab] title in
                guard let tab, let visit = tab.visitAwaitingTitle,
                      !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                tab.visitAwaitingTitle = nil
                self?.history.fillTitle(title, for: visit)
            }
            .store(in: &bag)
    }

    // MARK: - the page's own menu

    /// The article alone, or the page again.
    func read(_ tab: Tab) {
        if tab.reading {
            tab.reading = false
            tab.web.reload()
            return
        }
        tab.web.evaluateJavaScript(Reader.script) { [weak self, weak tab] answer, _ in
            MainActor.assumeIsolated {
                if (answer as? String) == "read" {
                    tab?.reading = true
                } else {
                    Feel.refuse()
                    self?.say(String(localized: "Nothing to read here"))
                }
            }
        }
    }

    /// Ads on or off for the site this tab is on, for this page and every
    /// one after it on the site.
    func shield(_ tab: Tab) {
        guard let host = tab.address?.host()?.lowercased() else { return }
        let off = !Shield.shared.isPaused(on: host)
        Shield.shared.pause(host, off)
        say(off ? String(localized: "Ads allowed on \(Address.host(tab.address!))") : String(localized: "Ads blocked on \(Address.host(tab.address!))"))
        tab.web.reload()
    }

    /// The share sheet, with the page itself among the things shared, so
    /// iOS can offer to add it to the Home Screen.
    func share(_ tab: Tab) {
        guard let url = tab.address else { return }
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = tab.label
        info.outputType = .general
        Present.share([url, tab.web, info, tab.web.viewPrintFormatter()], extra: [PDFActivity(tab: tab)])
    }

    /// The system's own find bar, over the keyboard.
    func find(_ tab: Tab) {
        finding = true
        tab.web.findInteraction?.presentFindNavigator(showingReplace: false)
        // The find bar rides on the keyboard and goes with it.
        findWatch = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                withAnimation(Motion.quick) { self.finding = false }
                if let watch = self.findWatch { NotificationCenter.default.removeObserver(watch) }
                self.findWatch = nil
            }
        }
    }

    func say(_ words: String) {
        toastTimer?.cancel()
        withAnimation(Motion.settle) { toast = words }
        let gone = DispatchWorkItem { [weak self] in
            withAnimation(Motion.settle) { self?.toast = nil }
        }
        toastTimer = gone
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.7, execute: gone)
    }

    /// A link held and sent to a tab of its own, in front or behind.
    // MARK: - a link held

    /// A link held: its page, live, over the one it's on.
    struct Peek: Identifiable {
        let id = UUID()
        let tab: Tab
        let url: URL
    }
    @Published var peek: Peek?

    func peek(_ url: URL, from opener: Tab?) {
        let tab = opener?.isPrivate == true
            ? Tab(configuration: Web.configuration(private: true), isPrivate: true)
            : Tab()
        prepare(tab)
        // In its card nothing covers it: no clock over its top, no bar
        // over its foot. Put right when it becomes a tab.
        tab.cover(top: 0, bottom: 0, least: 0, most: 0)
        tab.go(to: url)
        unselect(opener)
        Feel.nudge()
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { peek = Peek(tab: tab, url: url) }
    }

    /// The peeked page kept, as it is, scrolled where it was left: a tab
    /// beside this one, in front or behind.
    func keepPeek(behind: Bool) {
        guard let kept = peek?.tab else { return }
        unselect(active)
        PeekTap.remove(from: kept.web)
        let here = activeIndex.map { $0 + 1 } ?? tabs.count
        tabs.insert(kept, at: min(here, tabs.count))
        cover(kept)
        if behind {
            Feel.tick()
            say(String(localized: "Opened behind"))
        } else {
            active?.capture()
            activeID = kept.id
            chrome.unfold(animated: false)
        }
        // At once: the page is already where it will stay, full screen.
        peek = nil
        remember()
    }

    /// The hold that peeked a link also picked a word under it: let it go.
    /// Again when the peek closes, as iOS may pick it after the peek opens.
    private func unselect(_ tab: Tab?) {
        tab?.web.evaluateJavaScript("window.getSelection && window.getSelection().removeAllRanges()")
    }

    func dropPeek() {
        unselect(active)
        let gone = peek?.tab
        withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { peek = nil }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { gone?.close() }
    }

    func open(_ url: URL, private: Bool, behind: Bool) {
        let tab = `private`
            ? Tab(configuration: Web.configuration(private: true), isPrivate: true)
            : Tab()
        prepare(tab)
        let here = activeIndex.map { $0 + 1 } ?? tabs.count
        tabs.insert(tab, at: min(here, tabs.count))
        tab.go(to: url)
        if behind {
            Feel.tick()
            say(String(localized: "Opened behind"))
        } else {
            active?.capture()
            activeID = tab.id
            chrome.unfold(animated: false)
        }
        remember()
    }

    // MARK: - the field

    /// The address in front, to paste somewhere else.
    func copyAddress(_ tab: Tab) {
        guard let url = tab.address else { return }
        UIPasteboard.general.url = url
        say(String(localized: "Address copied"))
    }

    /// What was copied: gone to, or searched for.
    func pasteAndGo() {
        let words = UIPasteboard.general.url?.absoluteString ?? UIPasteboard.general.string ?? ""
        guard let url = Address.destination(for: words) else {
            say(String(localized: "Nothing to paste"))
            return
        }
        holding = false
        // A link to a page another tab already has: that tab.
        if let there = tabShowing(words) { return go(toOpen: there) }
        if active == nil { newTab() }
        typingTab()?.go(to: url)
        putAway()
    }

    func edit() {
        chrome.unfold(animated: true)
        // On a page of search results, the words searched for, to correct
        // them; anywhere else, the address.
        typed = active?.address.map {
            Engine.words(in: $0, custom: Prefs.shared.customEngine) ?? Address.pretty($0)
        } ?? ""
        holding = false
        editing = true
        caretAsked += 1
    }

    /// Other words in the field, with the caret after them, to go on typing.
    func retype(_ words: String) {
        typed = words
        caretAsked += 1
    }

    func dismiss() {
        putAway()
    }

    /// The field goes back to being the pill, on the keyboard's own curve,
    /// whichever way it was put away: tapped outside, dragged down, Go, or a
    /// suggestion. Said here rather than left to whoever watches `editing`,
    /// so no way out of the field can skip the animation.
    private func putAway() {
        // The keyboard is let go first, on its own: giving up the caret
        // inside the animated change made SwiftUI settle the field's exit
        // there and then, unanimated (the field vanished in one frame).
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        withAnimation(UIAccessibility.isReduceMotionEnabled ? Motion.quick : Keyboard.curve(0.3)) {
            editing = false
        }
        // What was typed stays while the field fades: emptied now, the
        // placeholder would flash in it on the way out. `edit` and `newTab`
        // set it afresh.
    }

    func submit() {
        let target = ending != nil
            ? Address.destination(for: completed)
            : Address.destination(for: typed)
        guard let url = target else {
            refusals += 1
            return
        }
        // A whole address another tab already has: that tab, as its row
        // on top of the list says, not the page a second time.
        if ending == nil, let there = tabShowing(typed) { return go(toOpen: there) }
        if active == nil { newTab() }
        // Typed as it is, with no scheme, and not finished from the list:
        // the field's guess at an address, not one you confirmed. If it
        // can't be found, it isn't tried again by itself unless you have
        // been there before (DNSRetry).
        let guessed = ending == nil && !typed.contains("://") && Address.url(from: typed) != nil
        let tab = typingTab()
        let load = tab?.go(to: url)
        if guessed { tab?.dnsRetry.typedGuess(url) }
        // An address typed (or finished from what was typed), not a search:
        // kept under the name it was typed by if the site sends you elsewhere.
        // A private tab keeps nothing, so nothing is noted for it.
        if let tab, !tab.isPrivate, ending != nil || Address.url(from: typed) != nil {
            typedTo[tab.id] = (url, Date())
        }
        // Typed without a scheme: the https:// is ours, to take back if
        // there is none there (see didFailProvisionalNavigation).
        if let load, let guess = Address.guessed(from: ending != nil ? completed : typed), guess == url {
            tab?.guessed = (guess, load)
        }
        putAway()
    }

    /// Where what was typed goes: the tab in front, but never a pin. A pin
    /// keeps its own site; a search or an address typed from it opens in a
    /// tab of its own, so the pin isn't left on the results (a tester found
    /// their searches "inside" a pin, with no way back).
    private func typingTab() -> Tab? {
        guard let here = active, here.pin != nil else { return active }
        here.capture()
        let tab = Tab(isPrivate: here.isPrivate)
        adopt(tab)
        activeID = tab.id
        // Typed from a pin, it is a new tab made from that pin.
        madeFrom = (tab.id, here.id)
        return tab
    }

    /// A tab picked from the sidebar while a new tab waited for typing: that
    /// blank tab goes, as when an open tab is picked from the suggestions.
    func pickBeside(_ tab: Tab) {
        if let here = active, here.isBlank, here.pin == nil, here.id != tab.id {
            if editing { putAway() }
            tabs.removeAll { $0.id == here.id }
            here.close()
        }
        select(tab)
    }

    func take(_ offer: Suggestion) {
        if let id = offer.tab, let there = tabs.first(where: { $0.id == id }) {
            return go(toOpen: there)
        }
        typingTab()?.go(to: offer.url)
        putAway()
    }

    /// To a tab already open on what was asked for, from the field.
    private func go(toOpen there: Tab) {
        putAway()
        // A blank tab that was only ever for typing goes.
        if let here = active, here.isBlank, here.id != there.id {
            tabs.removeAll { $0.id == here.id }
            here.close()
        }
        select(there)
    }

    /// The tab, other than this one, that has the page whose address was
    /// typed or pasted whole, tracking tags or not (CleanLink).
    private func tabShowing(_ words: String) -> Tab? {
        let isPage = CleanLink.pageTyped(words)
        let privately = active?.isPrivate ?? false
        return tabs.first { $0.id != activeID && $0.isPrivate == privately && isPage($0.address) }
    }

    private func guess() {
        let words = typed.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else {
            offers = []
            searches = []
            ending = nil
            asking?.cancel()
            return
        }
        let open = openTabs(for: words)
        var taken = Set(open.map(\.key))
        let marked = bookmarked(words).filter { !taken.contains($0.key) }
        taken.formUnion(marked.map(\.key))
        let places = history.suggestions(for: typed, limit: 4).filter { !taken.contains($0.key) }
        offers = Array((open + marked + places).prefix(4))
        // Grey after the caret only where Go goes: with the page typed
        // open in a tab, that is the tab, not what history would finish.
        ending = tabShowing(words) != nil ? nil : history.completion(for: typed, among: places)
        suggestSearches(for: words)
    }

    /// Bookmarks whose name or address has the words in it.
    private func bookmarked(_ words: String) -> [Suggestion] {
        let needle = words.lowercased()
        guard needle.count >= 2 else { return [] }
        return Bookmarks.flat(Bookmarks.shared.roots).compactMap { mark -> Suggestion? in
            guard let raw = mark.url, let url = URL(string: raw) else { return nil }
            let key = Address.pretty(url).lowercased()
            let bare = key.hasPrefix("www.") ? String(key.dropFirst(4)) : key
            guard bare.hasPrefix(needle) || bare.contains("." + needle) || mark.title.lowercased().contains(needle)
            else { return nil }
            return Suggestion(key: bare, title: mark.title, url: url)
        }
        .prefix(2)
        .map { $0 }
    }

    /// Tabs already open on what is being typed, other than this one.
    private func openTabs(for words: String) -> [Suggestion] {
        let needle = words.lowercased()
        guard needle.count >= 2 else { return [] }
        let privately = active?.isPrivate ?? false
        // A whole address names its tab too, and that tab comes first: it
        // is the one Go takes.
        let isPage = CleanLink.pageTyped(words)
        var whole: [Suggestion] = []
        var partly: [Suggestion] = []
        for tab in tabs {
            guard tab.id != activeID, tab.isPrivate == privately, let url = tab.address else { continue }
            let key = Address.pretty(url).lowercased()
            let bare = key.hasPrefix("www.") ? String(key.dropFirst(4)) : key
            let offer = Suggestion(key: bare, title: tab.title, url: url, tab: tab.id)
            if isPage(url) {
                whole.append(offer)
            } else if bare.hasPrefix(needle) || bare.contains("." + needle) || tab.title.lowercased().contains(needle) {
                partly.append(offer)
            }
        }
        return Array((whole + partly).prefix(2))
    }

    /// The engine's own suggestions, when they were asked for, and never
    /// from a private tab: what is typed goes to the engine as it is typed.
    private func suggestSearches(for words: String) {
        asking?.cancel()
        let template = Prefs.shared.searchTemplate
        // Searches made before come first, at once, and in a private tab
        // too, as the places do: they never leave the phone.
        let recent = history.searches(for: words, limit: 2).compactMap { phrase in
            Engine.url(for: phrase, template: template).map {
                Suggestion(key: phrase, title: "", url: $0, search: true, recent: true)
            }
        }
        searches = recent
        guard Prefs.shared.engineSuggestions, active?.isPrivate == false,
              Address.url(from: words) == nil,
              let url = Prefs.shared.engine.suggestions(for: words, custom: Prefs.shared.customSuggest)
        else { return }
        let task = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            let found = data.map(Engine.parseSuggestions) ?? []
            DispatchQueue.main.async {
                guard let self, self.typed.trimmingCharacters(in: .whitespaces) == words else { return }
                let had = Set(recent.map { $0.key.lowercased() })
                let fresh = found.filter { !had.contains($0.lowercased()) }.compactMap { phrase in
                    Engine.url(for: phrase, template: template).map {
                        Suggestion(key: phrase, title: "", url: $0, search: true)
                    }
                }
                self.searches = Array((recent + fresh).prefix(4))
            }
        }
        asking = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard self?.asking === task else { return }
            task.resume()
        }
    }

    // MARK: - between launches

    func remember(now: Bool = false) {
        if now {
            Session.write(shape)
            Sync.shared.publish(self)
            return
        }
        guard !saving else { return }
        saving = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            saving = false
            Session.write(shape)
            Sync.shared.publish(self)
        }
    }

    /// What is written down: every tab that has a web address, private
    /// ones never.
    private var shape: Session.Shape {
        let kept = tabs.filter { !$0.isPrivate && $0.address?.scheme?.hasPrefix("http") == true }
        return Session.Shape(
            tabs: kept.map { tab in
                Session.Entry(
                    url: tab.address!.absoluteString, title: tab.title, pin: tab.pin, key: tab.key,
                    seen: tab.id == activeID ? Date() : tab.seen,
                    pinID: tab.pinID, home: tab.pinHome?.absoluteString, pinName: tab.pinName,
                    history: tab.history
                )
            },
            // On an empty tab or a private one, which aren't written down:
            // -1, so the next launch opens on a new tab, not the first pin.
            active: kept.firstIndex { $0.id == activeID } ?? -1
        )
    }
}

extension Browser: WKNavigationDelegate, WKUIDelegate {
    /// The page's process ended (iOS took its memory back while Search sat
    /// in the background): the page comes back where it was, history and all.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        VideoSeek.shared.forget(webView)
        if let tab = tabs.first(where: { $0.web === webView }), tab.id == activeID {
            tab.reloadAfterTermination()
        } else if let tab = tabs.first(where: { $0.web === webView }) {
            tab.needsReload = true
        }
    }

    /// Before each page: the ad blocker goes on or off for the site it's
    /// heading to, so "off for this site" holds for the whole page. Links
    /// that aren't for a browser (mail, phone, the App Store) go to the app
    /// that handles them.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        guard let url = action.request.url, let scheme = url.scheme?.lowercased() else {
            decisionHandler(.allow, preferences)
            return
        }
        // In a peek a tap is for opening the page, never for following a
        // link inside it.
        if let peek, peek.tab.web === webView, action.navigationType == .linkActivated {
            decisionHandler(.cancel, preferences)
            return
        }
        if !["http", "https", "about", "data", "blob", "file"].contains(scheme) {
            decisionHandler(.cancel, preferences)
            if action.navigationType == .linkActivated || action.targetFrame?.isMainFrame != false {
                UIApplication.shared.open(url)
            }
            return
        }
        if action.targetFrame?.isMainFrame == true {
            armHiding(webView, for: url)
            // The frames that were told about the last page's darkening go
            // with it.
            if let tab = duskTab(for: webView) {
                tab.duskFrames.removeAll()
                // Back-forward cache restores may not deliver a response.
                tab.duskHTML = Dusk.host(of: url) != nil
            }
            // The computer's version of the site, when it was asked for.
            let desktop = Sites.shared.prefs(url).desktop == true
            preferences.preferredContentMode = desktop ? .desktop : .mobile
            webView.customUserAgent = desktop ? Web.desktopUserAgent : nil
            // Where the tab's own frame is going, and how: a site that
            // can't be found is tried again only for a plain GET (DNSRetry).
            tabs.first { $0.web === webView }?.dnsRetry.going(
                to: url, method: action.request.httpMethod,
                form: [.formSubmitted, .formResubmitted].contains(action.navigationType))
        }
        decisionHandler(.allow, preferences)
    }

    /// The site's text size and hidden bits, as soon as the page is its own.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        VideoSeek.shared.forget(webView)
        if let tab = duskTab(for: webView) {
            tab.beginDuskWait(tab.duskHTML && Dusk.shared.adapts(Dusk.host(of: webView.url)))
        }
        guard let tab = tabs.first(where: { $0.web === webView }) else { return }
        // A page came: no more tries at it, and the page that said it was
        // being tried goes (DNSRetry).
        tab.dnsRetry.stop()
        if tab.failure != nil { tab.failure = nil }
        apply(Sites.shared.prefs(tab.address), to: tab)
        tab.readGround()
        tab.readEdge(force: false)
        tab.revealAfterPaint()
    }

    /// The camera and the microphone: as decided for the site, or asked.
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        let site = URL(string: "\(origin.protocol)://\(origin.host)")
        let prefs = Sites.shared.prefs(site)
        let asked: [Choice]
        switch type {
        case .camera: asked = [prefs.camera ?? .ask]
        case .microphone: asked = [prefs.microphone ?? .ask]
        default: asked = [prefs.camera ?? .ask, prefs.microphone ?? .ask]
        }
        if asked.contains(.deny) {
            decisionHandler(.deny)
        } else if asked.allSatisfy({ $0 == .allow }) {
            decisionHandler(.grant)
        } else {
            decisionHandler(.prompt)
        }
    }

    /// What a page can't show is a download.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor response: WKNavigationResponse,
        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
    ) {
        let attachment = (response.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") ?? false
        if response.isForMainFrame, response.canShowMIMEType, !attachment, let tab = duskTab(for: webView) {
            let mime = response.response.mimeType?.lowercased()
            tab.duskHTML = mime == "text/html" || mime == "application/xhtml+xml"
        }
        decisionHandler(response.canShowMIMEType && !attachment ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        Downloads.shared.take(download, from: self)
        // A tab that only ever held the download has nothing to show: it
        // goes, and the page that offered the file is in front again.
        if let tab = tabs.first(where: { $0.web === webView }), webView.backForwardList.currentItem == nil {
            close(tab)
        }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        Downloads.shared.take(download, from: self)
    }

    /// Holding a link: open it in a new tab here or behind, copy it, share it.
    func webView(
        _ webView: WKWebView,
        contextMenuConfigurationForElement element: WKContextMenuElementInfo,
        completionHandler: @escaping @MainActor (UIContextMenuConfiguration?) -> Void
    ) {
        guard let url = element.linkURL else {
            completionHandler(nil)
            return
        }
        let privately = !webView.configuration.websiteDataStore.isPersistent
            || tabs.first(where: { $0.web === webView })?.isPrivate == true
        // No preview of our own: WebKit shows the page itself above the menu.
        let menu = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: String(localized: "Open in New Tab"), image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in
                    self?.open(url, private: privately, behind: false)
                },
                UIAction(title: String(localized: "Open Behind"), image: UIImage(systemName: "square.on.square")) { [weak self] _ in
                    self?.open(url, private: privately, behind: true)
                },
                UIAction(title: String(localized: "Copy Link"), image: UIImage(systemName: "link")) { _ in
                    UIPasteboard.general.url = url
                },
                UIAction(title: String(localized: "Share…"), image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    Present.share([url])
                },
            ])
        }
        completionHandler(menu)
    }

    /// The preview tapped: the link opens here.
    func webView(
        _ webView: WKWebView,
        contextMenuForElement element: WKContextMenuElementInfo,
        willCommitWithAnimator animator: UIContextMenuInteractionCommitAnimating
    ) {
        guard let url = element.linkURL else { return }
        animator.addCompletion { [weak webView] in
            webView?.load(URLRequest(url: url))
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        let tab = tabs.first { $0.web === webView }
        tab?.visitAwaitingTitle = nil
        if webView === active?.web { chrome.unfold(animated: true) }
        tab?.reading = false
        // A try at a site that couldn't be found keeps its page up until
        // the try is answered: taken down and put back for each, it blinked.
        if tab?.dnsRetry.flying != true { tab?.failure = nil }
        // See-through while the new page has nothing drawn yet (see Tab).
        webView.isOpaque = false
    }

    /// A page that couldn't be reached: said, with a way to try again.
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // A bare address typed, and no HTTPS where it led: over http://,
        // once (go forgets the guess), and the pill says Not secure.
        if let tab = tabs.first(where: { $0.web === webView }), let guessed = tab.guessed, guessed.load === navigation,
           let plain = Address.withoutHTTPS(guessed.url, after: error as NSError) {
            tab.go(to: plain)
            return
        }
        failed(webView, error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(webView, error)
    }

    private func failed(_ webView: WKWebView, _ error: Error) {
        if !webView.isLoading {
            webView.isOpaque = true
            duskTab(for: webView)?.endDuskWait()
            tabs.first { $0.web === webView }?.endWake()
        }
        let error = error as NSError
        // Stopped, replaced by another page, or handed to a download or an
        // app: not failures.
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled {
            // A try at a site that couldn't be found, stopped: the last
            // one, and its page goes as any stopped load's does.
            if let tab = tabs.first(where: { $0.web === webView }), tab.dnsRetry.flying, tab.failure != nil {
                tab.dnsRetry.stop()
                tab.failure = nil
            }
            return
        }
        if error.domain == "WebKitErrorDomain", [102, 204].contains(error.code) { return }
        guard let tab = tabs.first(where: { $0.web === webView }) else { return }
        tab.endWake()
        let url = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? tab.address
        guard let url else { return }
        // A site that couldn't be found may be there a moment later, as the
        // phone goes from Wi-Fi to cellular: tried again by itself, and
        // said so (DNSRetry).
        if error.domain == NSURLErrorDomain, DNSRetryPolicy.isLookupFailure(error.code) {
            let again = tab.dnsRetry.failed(url) { history.visited(site: $0) }
            tab.failure = Tab.Failure(url: url, reason: again
                ? String(localized: "This site can't be found. Trying again…")
                : Browser.reason(error))
            return
        }
        tab.dnsRetry.stop()
        tab.failure = Tab.Failure(url: url, reason: Browser.reason(error))
    }

    private static func reason(_ error: NSError) -> String {
        guard error.domain == NSURLErrorDomain else { return error.localizedDescription }
        switch error.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
            return String(localized: "You're offline.")
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return String(localized: "This site can't be found. Check the address.")
        case NSURLErrorTimedOut:
            return String(localized: "The site took too long to answer.")
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted,
             NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateNotYetValid,
             NSURLErrorServerCertificateHasUnknownRoot:
            return String(localized: "The site's secure connection can't be trusted.")
        case NSURLErrorCannotConnectToHost:
            return String(localized: "The site isn't answering.")
        default:
            return error.localizedDescription
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Drawn: opaque again, so a page without a background of its own
        // stays white under its text, as it was made.
        webView.isOpaque = true
        guard let tab = tabs.first(where: { $0.web === webView }),
              let url = tab.address
        else { return }
        let typed = typedTo.removeValue(forKey: tab.id)
        let title = (webView.title ?? tab.title).trimmingCharacters(in: .whitespacesAndNewlines)
        let visit = history.record(webView.url ?? url, title: title, in: tab, typed: typed)
        tab.visitAwaitingTitle = title.isEmpty ? visit : nil
        Favicons.shared.fetch(for: tab)
        tab.readGround()
        // Again once the page is built: a page can set its own text size.
        apply(Sites.shared.prefs(url), to: tab)
        // A restored document from an older session may have no script.
        if tab.duskHTML, tab.duskNative == nil, !tab.duskPending { duskLook(tab) }
    }

    /// A link asking for a new window gets a new tab — a real one, built on
    /// the configuration WebKit hands over, so the page that opened it can
    /// still talk to it ("Sign in with…" windows need `window.opener`).
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // A full-size window a script opens onto another site, from a tap
        // on anything (the "click anywhere" ads of streaming and download
        // sites), is refused while Shield is on for the opener's site. A
        // real link (target=_blank), a form, a sized window (Sign in with…),
        // a blank one the page writes into, and anything on the opener's own
        // site still open as they always did.
        let openerHost = webView.url?.host()?.lowercased()
        if Shield.shared.enabled, !Shield.shared.isPaused(on: openerHost), Browser.popUnder(action, windowFeatures, from: webView.url) {
            say(String(localized: "Pop-up blocked"))
            return nil
        }
        // The child must not share the opener's content controller: closing
        // the child would strip the opener's scripts (the Mac learned this).
        configuration.userContentController = WKUserContentController()
        // A window opened from a private tab is private too: it shares the
        // opener's store, which WebKit has already put in the configuration.
        let opener = tabs.first { $0.web === webView } ?? (peek?.tab.web === webView ? peek?.tab : nil)
        let tab = Tab(configuration: configuration, isPrivate: opener?.isPrivate == true || !webView.configuration.websiteDataStore.isPersistent)
        // A page opened it, a peeked one too: its page may close it again
        // (see webViewDidClose).
        tab.opener = opener?.id
        active?.capture()
        // Next to the tab it came from, as a link opened from the menu is.
        prepare(tab)
        let here = opener.flatMap { o in tabs.firstIndex { $0 === o } }.map { $0 + 1 } ?? tabs.count
        tabs.insert(tab, at: min(here, tabs.count))
        activeID = tab.id
        chrome.unfold(animated: false)
        return tab.web
    }

    /// A window a script opens, full size, onto a site other than the
    /// opener's: what an ad that takes over a tap looks like.
    static func popUnder(_ action: WKNavigationAction, _ features: WKWindowFeatures, from opener: URL?) -> Bool {
        if action.navigationType == .linkActivated || action.navigationType == .formSubmitted { return false }
        if features.width != nil || features.height != nil { return false }
        guard let target = action.request.url, let scheme = target.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let there = target.host()?.lowercased()
        else { return false }
        guard let here = opener?.host()?.lowercased() else { return false }
        // Signing in or paying somewhere else, in a window of its own, is
        // what such windows are for.
        let path = target.path().lowercased()
        let signing = ["accounts.", "login.", "auth.", "appleid.", "id.", "signin.", "sso."].contains { there.hasPrefix($0) }
            || ["oauth", "authorize", "/login", "/signin", "/sso", "/auth"].contains { path.contains($0) }
            || ["paypal.com", "stripe.com", "apple.com", "google.com", "microsoftonline.com", "live.com"].contains { site(there) == $0 }
        if signing { return false }
        return site(here) != site(there)
    }

    /// A host's site, near enough: its last two labels, or three under a
    /// two-letter country's second level (bbc.co.uk, not co.uk).
    static func site(_ host: String) -> String {
        let labels = host.split(separator: ".")
        guard labels.count > 2 else { return host }
        let second = labels[labels.count - 2]
        let keep = labels.last!.count == 2 && ["co", "com", "org", "net", "ac", "gov", "edu", "ne", "or"].contains(second) ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }

    /// A page asking to close itself: a sign-in window, once done.
    func webViewDidClose(_ webView: WKWebView) {
        guard let tab = tabs.first(where: { $0.web === webView }),
              Browser.pageMayClose(openedByPage: tab.opener != nil, pinned: tab.pin != nil)
        else { return }
        // Back on the page that opened it, where the sign-in was started,
        // not on the tab that happens to come after it.
        if activeID == tab.id, let home = tabs.first(where: { $0.id == tab.opener }) {
            home.seen = Date()
            activeID = home.id
        }
        close(tab)
    }

    /// Whether a page's own close() takes its tab away. A tab you opened
    /// yourself is not the page's to close: WebKit lets a page close any tab
    /// whose history is one page long, and a sign-in that comes back by
    /// redirects leaves exactly that, so its landing page took the tab away
    /// before the sign-in was kept, and any page could do the same to a tab
    /// just opened (the Mac learned this). Nor a pin, which closing only
    /// sends home. Only a tab a page opened closes itself.
    static func pageMayClose(openedByPage: Bool, pinned: Bool) -> Bool {
        openedByPage && !pinned
    }
}

/// The pill's fold: 0 open, 1 folded down to the site's name.
@MainActor
final class Chrome: ObservableObject {
    @Published private(set) var fold: CGFloat = 0 {
        didSet {
            if fold == 0 { opening = false }
            if fold != oldValue { moved?() }
        }
    }
    /// Where the fold came to rest: folded or open. Pages are told only
    /// when it settles, so a fixed button doesn't jitter with every scroll.
    private(set) var folded = false {
        didSet { if folded != oldValue { settled?() } }
    }
    var settled: (() -> Void)?
    /// Told whenever the fold changes, for what the page is told it covers.
    var moved: (() -> Void)?

    /// How far a page has to travel to fold the pill all the way, were the
    /// finger to carry it the whole way (it carries it a third, below).
    private let travel: CGFloat = 66

    /// Safari's fold, measured frame by frame from a recording of it on the
    /// Duo: the bar follows the scroll for the first third of the way, then
    /// lets go and a critically damped spring (about a third of a second)
    /// takes it the rest, carrying on at the speed the finger left it. The
    /// same both ways.
    private let commit: CGFloat = 1.0 / 3

    /// How fast the fold was moving under the finger, per second, for the
    /// spring to carry on from.
    private var velocity: CGFloat = 0
    private var lastStep: CFTimeInterval = 0

    func follow(_ event: Scrolled) {
        switch event {
        case .by(let delta):
            // Re-laying out the viewport under a moving bar can send
            // another scroll callback with the very same offset.
            guard abs(delta) > 0.001 else { return }
            if link != nil {
                // Already let go: a scroll the same way rides along with the
                // spring; one the other way takes the bar back from it.
                if (delta > 0 && tweenTo == 1) || (delta < 0 && tweenTo == 0) { return }
                stopTween()
            }
            let next = min(1, max(0, fold + delta / travel))
            let now = CACurrentMediaTime()
            let step = now - lastStep
            velocity = step > 0 && step < 0.1 ? 0.6 * velocity + 0.4 * (next - fold) / CGFloat(step) : 0
            lastStep = now
            // Scrolling back up opens it: the page hears the open cover at
            // once, so its bar is up before the pill grows into it.
            if delta < 0, next < fold, !opening { opening = true; moved?() }
            if delta > 0, opening { opening = false }
            if next != fold { fold = next }
            // A third of the way: the spring finishes it.
            if delta > 0, fold < 1, fold >= commit {
                folded = true
                tween(to: 1)
            } else if delta < 0, fold > 0, fold <= 1 - commit {
                folded = false
                tween(to: 0)
            }
        case .top:
            unfold(animated: true)
        case .rest:
            guard link == nil else { return }
            let target: CGFloat = fold > 0.5 ? 1 : 0
            folded = target == 1
            guard target != fold else { return }
            velocity = 0
            tween(to: target)
        }
    }

    /// A tap on the small address takes over from the page's momentum.
    /// Otherwise the next deceleration event folds the bar straight back.
    func expand(over tab: Tab) {
        if tab.web.scrollView.isDecelerating { tab.web.scrollView.stopScrollingAndZooming() }
        unfold(animated: true)
    }

    func unfold(animated: Bool) {
        folded = false
        guard fold != 0 else { stopTween(); return }
        if animated {
            tween(to: 0)
        } else {
            stopTween()
            fold = 0
        }
    }

    // MARK: Settling, a frame at a time
    //
    // Not withAnimation: that set the fold at its end at once, so the page
    // was told its new cover in one step and WebKit moved a site's fixed
    // bar whenever it next laid out, behind the pill as it grew. Stepped
    // per frame, as a scroll steps it, the pill, the blur under it and the
    // page's own bar all follow the one value together.

    private var link: CADisplayLink?
    private var tweenFrom: CGFloat = 0
    private var tweenTo: CGFloat = 0
    private var tweenStart: CFTimeInterval = 0
    private var tweenVelocity: CGFloat = 0
    /// Long enough for the spring to come to rest (ωt ≈ 9).
    private let tweenLength: CFTimeInterval = 0.5
    /// The spring's natural frequency: Safari's settles in about 0.33 s
    /// (SwiftUI's response 0.36, damping 1).
    private let omega: CGFloat = 17.5

    /// The fold the page is told it's under: open as soon as the pill sets
    /// off to open, where the pill is otherwise.
    ///
    /// WebKit moves a site's fixed bar up (more of the page covered) only
    /// once the cover stops changing, so stepped along with a pill growing
    /// open, the bar stalled and the pill grew into it. Told at once, the bar
    /// is up a frame or two later, before the pill reaches it. Down (folding)
    /// WebKit follows every step, so there the page follows the pill.
    var cover: CGFloat { opening ? 0 : fold }
    /// On its way open, by a tween or by scrolling back up.
    private var opening = false

    private func value(at time: CFTimeInterval) -> CGFloat {
        let t = CGFloat(max(0, min(tweenLength, time - tweenStart)))
        // Critically damped: no overshoot, starting at the finger's speed.
        let offset = tweenFrom - tweenTo
        let x = tweenTo + (offset + (tweenVelocity + omega * offset) * t) * exp(-omega * t)
        return min(1, max(0, x))
    }

    private func tween(to target: CGFloat) {
        // Already on its way there (each scroll event near the top asks
        // again): carry on rather than start over.
        if link != nil, tweenTo == target { return }
        tweenFrom = fold
        tweenTo = target
        tweenStart = CACurrentMediaTime()
        // Only the finger's speed toward the target carries over.
        tweenVelocity = (target - fold) * velocity > 0 ? max(-8, min(8, velocity)) : 0
        velocity = 0
        let wasOpening = opening
        opening = target < fold
        defer { if opening != wasOpening { moved?() } }
        if link == nil {
            let link = CADisplayLink(target: Tick(self), selector: #selector(Tick.step))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    private func stopTween() {
        link?.invalidate()
        link = nil
    }

    fileprivate func step(_ now: CFTimeInterval) {
        let done = now - tweenStart >= tweenLength
        let next = done ? tweenTo : value(at: now)
        if done { stopTween() }
        if next != fold { fold = next }
    }

    /// The display link holds its target strongly: this holds the chrome
    /// weakly, so neither keeps the other.
    private final class Tick: NSObject {
        weak var chrome: Chrome?
        init(_ chrome: Chrome) { self.chrome = chrome }
        @objc func step(_ link: CADisplayLink) {
            MainActor.assumeIsolated { chrome?.step(link.targetTimestamp) }
        }
    }
}

enum Session {
    struct Entry: Codable {
        var url: String
        var title: String
        var pin: String?
        /// The name of its picture on disk.
        var key: String?
        /// When it was last the one in front.
        var seen: Date? = nil
        /// A pin's id, the page it was pinned at, its name: the Mac's.
        var pinID: UUID? = nil
        var home: String? = nil
        var pinName: String? = nil
        /// Its back and forward pages, as WebKit keeps them: so a tab
        /// brought back after iOS closed Search still goes back.
        var history: Data? = nil
    }

    struct Shape: Codable {
        var tabs: [Entry]
        var active: Int
    }

    private static var file: URL { Store.file("session.json") }

    static func read() -> Shape {
        guard let data = try? Data(contentsOf: file),
              let shape = try? JSONDecoder().decode(Shape.self, from: data)
        else { return Shape(tabs: [], active: 0) }
        return shape
    }

    private static var closedFile: URL { Store.file("closed.json") }

    static func readClosed() -> [Entry] {
        guard let data = try? Data(contentsOf: closedFile),
              let list = try? JSONDecoder().decode([Entry].self, from: data)
        else { return [] }
        return list
    }

    static func writeClosed(_ list: [Entry]) {
        let file = closedFile
        DispatchQueue.global(qos: .utility).async {
            guard let data = try? JSONEncoder().encode(list) else { return }
            try? data.write(to: file, options: .atomic)
        }
    }

    static func write(_ shape: Shape) {
        let file = Session.file
        DispatchQueue.global(qos: .utility).async {
            guard let data = try? JSONEncoder().encode(shape) else { return }
            try? data.write(to: file, options: .atomic)
        }
    }
}


/// A web link held on a page: found under the finger, then handed on to be
/// peeked. iOS's own link menu is kept off web links (see the page's style),
/// so this is the only thing a hold on one does.
final class Peeker: UILongPressGestureRecognizer, UIGestureRecognizerDelegate {
    private let found: (URL) -> Void

    init(found: @escaping (URL) -> Void) {
        self.found = found
        super.init(target: nil, action: nil)
        minimumPressDuration = 0.4
        delegate = self
        addTarget(self, action: #selector(held))
    }

    @objc private func held() {
        guard state == .began, let web = view as? WKWebView else { return }
        let scroll = web.scrollView
        let at = location(in: scroll)
        let zoom = max(0.01, scroll.zoomScale)
        let x = at.x / zoom, y = at.y / zoom
        let probe = """
        (function (x, y) {
          var e = document.elementFromPoint(x - window.scrollX, y - window.scrollY);
          var a = e && e.closest && e.closest('a[href]');
          return a && /^https?:/.test(a.href) ? a.href : null;
        })(\(x), \(y))
        """
        web.evaluateJavaScript(probe) { [found] result, _ in
            guard let raw = result as? String, let url = URL(string: raw) else { return }
            found(url)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

private extension Optional where Wrapped == [UIGestureRecognizer] {
    var orEmpty: [UIGestureRecognizer] { self ?? [] }
}
