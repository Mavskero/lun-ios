import SwiftUI
import WebKit

/// Settings: a short list, in the system's own form, the way the Mac's is a
/// short window. Reached from the gear at the foot of the sheet of tabs.
struct Settings: View {
    @ObservedObject var browser: Browser
    @ObservedObject var prefs = Prefs.shared
    @Environment(\.dismiss) private var done

    @State private var askingData = false
    @State private var askingHistory = false
    @State private var askingErase = false
    @ObservedObject private var sync = Sync.shared
    @ObservedObject private var lists = Lists.shared
    #if DEBUG
    /// `-appearance YES`: Settings opens on Appearance, for its pictures.
    @State private var appearance = UserDefaults.standard.bool(forKey: "appearance")
    #endif

    var body: some View {
        NavigationStack {
            Form {
                DefaultBrowserSection()

                Section {
                    NavigationLink {
                        DownloadManagerView(embedded: true)
                    } label: {
                        Label("Downloads", systemImage: "arrow.down.circle")
                    }
                    NavigationLink {
                        VideoGestureSettings()
                    } label: {
                        Label("Video Gestures", systemImage: "play.rectangle")
                    }
                }

                Section {
                    Picker("Search with", selection: $prefs.engine) {
                        ForEach(Engine.allCases) { engine in
                            Text(engine.title).tag(engine)
                        }
                    }
                    if prefs.engine == .custom {
                        TextField("https://example.com/search?q=%s", text: $prefs.customEngine)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.scaled(15))
                            .foregroundStyle(Engine.accepts(prefs.customEngine) || prefs.customEngine.isEmpty ? Palette.ink : .red)
                    }
                    Toggle("Search suggestions", isOn: $prefs.engineSuggestions).tint(.green)
                    if prefs.engine == .custom, prefs.engineSuggestions {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Suggestions address (optional)")
                                .font(.scaled(12))
                                .foregroundStyle(Palette.muted)
                            TextField("https://example.com/suggest?q=%s", text: $prefs.customSuggest)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.scaled(15))
                                .foregroundStyle(Engine.suggestionAccepts(prefs.customSuggest) || prefs.customSuggest.isEmpty ? Palette.ink : .red)
                        }
                    }
                } footer: {
                    if prefs.engineSuggestions, prefs.engine == .custom {
                        if Engine.suggestionAccepts(prefs.customSuggest) {
                            Text("What you type is sent to the suggestions address as you type, so it can suggest searches. Never from private tabs.")
                        } else {
                            Text("A custom engine has no suggestions until you give it an https address, so nothing is sent.")
                        }
                    } else if prefs.engineSuggestions {
                        Text("What you type is sent to \(prefs.engine.name(custom: prefs.customEngine)) as you type, so it can suggest searches. Never from private tabs.")
                    } else {
                        Text("Words typed in the field go to this search when they aren't an address. Nothing you type is sent anywhere until you press Go.")
                    }
                }

                Section {
                    StartBookmarksLink()
                } header: {
                    Text("On New tab")
                } footer: {
                    Text("Choose up to 8 bookmarks. Leave all unchecked for a blank start page.")
                }

                Section {
                    Picker("Close tabs", selection: $prefs.autoClose) {
                        ForEach(AutoClose.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Lock private tabs", isOn: $prefs.lockPrivate).tint(.green)
                } footer: {
                    Text("Tabs you haven't looked at for that long close by themselves; pinned tabs never do. Locked private tabs ask for Face ID when you come back to Lun.")
                }

                Section {
                    Toggle("Block ads and trackers", isOn: $prefs.shield).tint(.green)
                        .onChange(of: prefs.shield) { _, _ in
                            Shield.shared.apply(to: browser.tabs.map { $0.web.configuration.userContentController })
                        }
                    if prefs.shield {
                        Toggle("Block floating ads", isOn: Binding(
                            get: { FloatingAds.on },
                            set: { on in
                                FloatingAds.on = on
                                Shield.shared.apply(to: browser.tabs.map { $0.web.configuration.userContentController })
                                prefs.objectWillChange.send()
                            }
                        )).tint(.green)
                        Toggle("Stronger ad blocking", isOn: $lists.enabled).tint(.green)
                        if lists.enabled {
                            ListsStatus(lists: lists)
                        }
                    }
                } footer: {
                    if prefs.shield, lists.enabled {
                        Text("uBlock Origin's lists, EasyList, EasyPrivacy, Peter Lowe's list and wBlock's, downloaded from ublockorigin.github.io, pgl.yoyo.org and raw.githubusercontent.com, and again each week. Nothing about you is sent. If a site breaks, hold the address and allow ads on that site alone.")
                    } else {
                        Text("EasyList, Fanboy's Annoyances, EasyPrivacy, EasyList China, CJX's Annoyance List and AdGuard's Chinese and mobile filters are built in, with their page rules, so ads, trackers and floating ads are stopped before they show. Floating ads also catches the boxes a page pins over itself holding another site's ad. If a site breaks, hold the address and allow ads on that site alone.")
                    }
                }

                Section {
                    Toggle("Refuse cookie banners", isOn: $prefs.refusesCookieBanners).tint(.green)
                        .onChange(of: prefs.refusesCookieBanners) { _, _ in
                            Shield.shared.apply(to: browser.tabs.map { $0.web.configuration.userContentController })
                        }
                } footer: {
                    Text("A site's cookie pop-up is answered No and closed, usually before you see it.")
                }

                BackGestureSection()

                Section {
                    Toggle("Sync with iCloud", isOn: Binding(
                        get: { prefs.sync },
                        set: { prefs.turnSync($0) }
                    )).tint(.green)
                    if prefs.sync {
                        Toggle("Pins from the Mac", isOn: Binding(
                            get: { prefs.syncPins },
                            set: { sync.syncPins($0) }
                        )).tint(.green)
                    }
                    if prefs.sync, prefs.syncPins, sync.spaces.count > 1 {
                        Picker("Pins from", selection: Binding(
                            get: { sync.pinSpace },
                            set: { sync.choose(space: $0) }
                        )) {
                            ForEach(sync.spaces) { Text($0.name).tag($0.id) }
                        }
                    }
                    if prefs.sync, let problem = sync.problem {
                        Text(problem).foregroundStyle(Palette.muted)
                    }
                    Button("Delete Lun's Data from iCloud", role: .destructive) {
                        askingErase = true
                    }
                } footer: {
                    Text(Device.pad
                         ? "Your open tabs, pins, bookmarks, search engine and appearance, the same on your iPad and your Mac, through your own iCloud. Encrypted end to end: nobody else, us included, can read it. Private tabs never."
                         : "Your open tabs, pins, bookmarks, search engine and appearance, the same on your iPhone and your Mac, through your own iCloud. Encrypted end to end: nobody else, us included, can read it. Private tabs never." as LocalizedStringKey)
                }

                Section {
                    MyInfoRow()
                    Toggle("Fill Forms", isOn: $prefs.fillForms).tint(.green)
                        .onChange(of: prefs.fillForms) { _, _ in
                            Shield.shared.apply(to: browser.tabs.map { $0.web.configuration.userContentController })
                        }
                } footer: {
                    Text("Tap a form's name, email or address field and Fill comes up over the keyboard. Nothing of yours goes into a page until you tap it.")
                }

                Section {
                    Toggle("Handoff", isOn: $prefs.handoff).tint(.green)
                } footer: {
                    Text("The page you're on shows up on your Mac, and your Mac's page here, through Apple's Handoff: your own devices, nearby, on the same Apple Account. Private tabs never. Handoff itself keeps nothing.")
                }

                Section {
                    AppearanceRow(prefs: prefs)
                }

                if browser.roomy {
                    Section {
                        Picker("Wide screen layout", selection: $prefs.wideLayout) {
                            ForEach(WideLayout.allCases) { Text($0.title).tag($0) }
                        }
                        if prefs.wideLayout == .tabBar {
                            Toggle("Sidebar", isOn: $prefs.topSidebar)
                        } else {
                            Toggle("Sidebar", isOn: $prefs.sidebar)
                        }
                    } footer: {
                        if prefs.wideLayout == .tabBar {
                            Text("On the open Duo's inner screen and on iPad: Safari's toolbar and a row of tabs along the top. Swipe right from the middle of the page, or tap the sidebar button, for the sidebar with the pins and the tabs; swipe left to put it away. The screen's edges still go back.")
                        } else {
                            Text("The pins and the tabs beside the page, as on the Mac, while the screen is wide enough.")
                        }
                    }
                }

                Section {
                    Button("Clear History…") {
                        askingHistory = true
                    }
                    Button("Clear Cookies and Website Data", role: .destructive) {
                        askingData = true
                    }
                } footer: {
                    Text(Device.pad
                         ? "History, icons and site data live on this iPad and nowhere else, even with sync on."
                         : "History, icons and site data live on this iPhone and nowhere else, even with sync on." as LocalizedStringKey)
                }

                Section {
                    Link("Lun is open source", destination: URL(string: "https://github.com/petterblaasmo/lun-ios")!)
                    LabeledContent("Version", value: Self.version)
                } footer: {
                    Text(Device.pad
                         ? "No telemetry, no analytics, no crash reports: the only things that leave your iPad are the pages you ask for and their icons, and the ad blocking lists if you turn them on."
                         : "No telemetry, no analytics, no crash reports: the only things that leave your iPhone are the pages you ask for and their icons, and the ad blocking lists if you turn them on." as LocalizedStringKey)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            #if DEBUG
            .navigationDestination(isPresented: $appearance) { AppearancePage(prefs: prefs) }
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { done() }
                }
            }
            .confirmationDialog(
                "Your tabs, pins, bookmarks and settings leave iCloud, for every device. What is on each device stays.",
                isPresented: $askingErase, titleVisibility: .visible
            ) {
                Button("Delete from iCloud", role: .destructive) {
                    prefs.turnSync(false)
                    sync.erase()
                    browser.say(String(localized: "Deleted from iCloud"))
                }
            }
            .modifier(ClearHistoryDialog(browser: browser, isPresented: $askingHistory))
            .confirmationDialog(
                "Every site you're signed in to will sign you out.",
                isPresented: $askingData, titleVisibility: .visible
            ) {
                Button("Clear Cookies and Website Data", role: .destructive) {
                    WKWebsiteDataStore.default().removeData(
                        ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast
                    ) {
                        browser.say(String(localized: "Website data cleared"))
                    }
                }
            }
        }
        .tint(Palette.ink)
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }
}

private struct VideoGestureSettings: View {
    @AppStorage(VideoGesture.holdKey) private var hold = true
    @AppStorage(VideoGesture.verticalKey) private var vertical = true
    @AppStorage(VideoGesture.brightnessKey) private var brightness = VideoGesture.standard
    @AppStorage(VideoGesture.volumeKey) private var volume = VideoGesture.standard

    var body: some View {
        Form {
            Section {
                Toggle("Hold for 3× Speed", isOn: $hold).tint(.green)
            } footer: {
                Text("Hold a playing video for 3× speed. Release to return to the previous speed.")
            }
            Section {
                Toggle("Adjust Brightness and Volume", isOn: $vertical).tint(.green)
                if vertical {
                    sensitivity("Brightness", "sun.max", $brightness)
                    sensitivity("Volume", "speaker.wave.2", $volume)
                    Button("Reset Sensitivity") {
                        brightness = VideoGesture.standard
                        volume = VideoGesture.standard
                    }
                    .disabled(brightness == VideoGesture.standard && volume == VideoGesture.standard)
                }
            } footer: {
                Text("Swipe up or down along the left edge of a video for screen brightness, or along the right edge for volume. Each percentage is the change for half a screen of travel.")
            }
            Section {
                Label("Swipe horizontally to seek", systemImage: "arrow.left.and.right")
            } footer: {
                Text("One video width spans the full duration. Gestures work on the page and in full screen.")
            }
        }
        .navigationTitle("Video Gestures")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func sensitivity(_ title: LocalizedStringKey, _ icon: String, _ value: Binding<Double>) -> some View {
        VStack(spacing: 4) {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Text(value.wrappedValue / 100, format: .percent.precision(.fractionLength(0)))
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: value, in: VideoGesture.range, step: 5)
                .accessibilityLabel(Text(title))
                .accessibilityValue(Text(value.wrappedValue / 100, format: .percent.precision(.fractionLength(0))))
        }
        .padding(.vertical, 3)
    }
}

/// Where the stronger lists are at: being made, made (when, and how many
/// rules), or not made, with the way to try again.
struct ListsStatus: View {
    @ObservedObject var lists: Lists

    var body: some View {
        if lists.working {
            HStack(spacing: 10) {
                ProgressView()
                Text("Downloading and preparing the lists…")
            }
            .foregroundStyle(Palette.muted)
        } else if let problem = lists.problem {
            Text(problem).foregroundStyle(Palette.muted)
            Button("Try Again") { lists.refresh() }
        } else if let updated = lists.updated {
            Text("\(lists.rules.formatted()) rules, updated \(updated.formatted(.relative(presentation: .named)))")
                .foregroundStyle(Palette.muted)
        }
    }
}

struct DefaultBrowserSection: View {
    @State private var status: Bool?
    @Environment(\.scenePhase) private var phase
    private var shouldRemind: Bool { status == false && !DefaultBrowser.sideStoreBuild }

    var body: some View {
        if DefaultAsk.shown {
            Section {
                Button {
                    DefaultBrowser.openSettings()
                } label: {
                    if shouldRemind { reminder } else { row }
                }
                // While Lun isn't the default, the row wears the aura: a
                // reminder at the edge of the eye, not a banner.
                .listRowBackground(shouldRemind ? AnyView(Aura()) : AnyView(Color(uiColor: .secondarySystemGroupedBackground)))
            } footer: {
                if status == true {
                    Text("Links you tap in other apps open here.")
                } else if DefaultBrowser.sideStoreBuild {
                    Text("Choose Lun under Browser App in Settings. Lun only appears if the signing profile includes Apple's default browser entitlement.")
                }
            }
            .task(id: phase) {
                if phase == .active, let current = DefaultAsk.status() { status = current }
            }
        }
    }

    /// Lun is the default, or iOS won't say: the plain row.
    private var row: some View {
        HStack {
            Text("Default browser app")
                .foregroundStyle(Palette.ink)
            Spacer()
            Text(status == true ? "Lun" : "")
                .foregroundStyle(Palette.muted)
            chevron
        }
    }

    /// Lun isn't the default: what it would do, and the way there.
    private var reminder: some View {
        HStack(spacing: 12) {
            Image(systemName: "link")
                .font(.scaled(15, weight: .medium))
                .foregroundStyle(Palette.ink)
                .frame(width: 34, height: 34)
                .background(Palette.ground.opacity(0.7), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text("Make Lun your default browser")
                    .font(.scaled(16, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Text("Links you tap in other apps open here.")
                    .font(.scaled(13))
                    .foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 0)
            chevron
        }
        .padding(.vertical, 4)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.scaled(12, weight: .semibold))
            .foregroundStyle(Palette.faint)
    }
}

enum DefaultBrowser {
    // SideStore may remove the entitlement on re-signing. Keep the link to
    // Settings available without prompting people to select a missing app.
    #if SIDESTORE
    static let sideStoreBuild = true
    #else
    static let sideStoreBuild = false
    #endif

    /// The build requests browser support. iOS checks the installed signature.
    static var eligible: Bool {
        #if DEFAULT_BROWSER
        return true
        #else
        return false
        #endif
    }

    /// Asked of the system, which allows only a few asks a day: nil when
    /// it won't say.
    static func isDefault() -> Bool? {
        if #available(iOS 18.2, *) {
            return try? UIApplication.shared.isDefault(.webBrowser)
        }
        return nil
    }

    /// Settings, at the list of default apps where it can.
    static func openSettings() {
        Task { @MainActor in
            if #available(iOS 18.3, *),
               let url = URL(string: UIApplication.openDefaultApplicationsSettingsURLString),
               await UIApplication.shared.open(url) { return }
            if let url = URL(string: UIApplication.openSettingsURLString) {
                await UIApplication.shared.open(url)
            }
        }
    }
}

struct ClearHistoryDialog: ViewModifier {
    let browser: Browser
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                "Clear the history of…", isPresented: $isPresented, titleVisibility: .visible
            ) {
                Button("The last hour") { clear(since: Date().addingTimeInterval(-3600)) }
                Button("Today") { clear(since: Calendar.current.startOfDay(for: Date())) }
                Button("Today and yesterday") {
                    clear(since: Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: Date()))!)
                }
                Button("All time", role: .destructive) { clear(since: nil) }
            }
    }

    /// History from a moment on, or all of it; all of it takes the icons too.
    private func clear(since moment: Date?) {
        browser.history.forget(since: moment)
        if moment == nil { Favicons.shared.forgetAll() }
        browser.forgetClosed()
        Feel.tick()
        browser.say(String(localized: "History cleared"))
    }
}
