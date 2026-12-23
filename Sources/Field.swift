import SwiftUI

/// The address field: the pill, lifted above the keyboard, with what it thinks
/// you mean above it. The first suggestion is the one Go takes, so it is the one
/// that looks taken; the rest of the address it guessed is typed in for you,
/// selected, as on the Mac.
///
/// On an empty tab it is the only thing on screen, with the Mac's slow breath
/// under it. Drag it down, or tap the page, to put it away.
struct Field: View {
    @ObservedObject var browser: Browser
    let space: Namespace.ID
    /// Under Safari's toolbar (TopBar.swift): typing happens in the toolbar's
    /// own address box, so here is only what it thinks you mean, pushed up
    /// to put away.
    var top = false

    @State private var drop: CGFloat = 0
    private var blank: Bool { browser.active?.isBlank ?? true }

    /// Put text in the field with the caret after it, to go on typing.
    private func fill(_ text: String) {
        browser.retype(text)
    }

    var body: some View {
        VStack(spacing: 8) {
            if !top { Spacer(minLength: 0) }

            if !(browser.offers.isEmpty && browser.searches.isEmpty) {
                offers
                    .transition(.scale(0.98, anchor: top ? .top : .bottom).combined(with: .opacity))
            } else if blank, browser.typed.isEmpty {
                // Only the bookmarks picked for the start page.
                Start(browser: browser)
                    .padding(browser.rail.edge, browser.rail.on ? browser.rail.width : 0)
                    .transition(.opacity)
            }

            if top { Spacer(minLength: 0) } else { AddressField(browser: browser, space: space) }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
        .padding(.top, top ? 10 : 0)
        .offset(y: drop)
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    drop = top ? min(0, value.translation.height) : max(0, value.translation.height)
                }
                .onEnded { value in
                    let landing = (value.translation.height + value.velocity.height * 0.15) * (top ? -1 : 1)
                    if landing > 90 {
                        browser.dismiss()
                    }
                    withAnimation(Motion.settle) { drop = 0 }
                }
        )
        .animation(Motion.settle, value: browser.offers)
        .animation(Motion.settle, value: browser.searches)
    }

    private var offers: some View {
        VStack(spacing: 2) {
            ForEach(Array((browser.offers + browser.searches).enumerated()), id: \.element.id) { index, offer in
                Button {
                    Feel.tick()
                    browser.take(offer)
                } label: {
                    HStack(spacing: 10) {
                        if offer.search {
                            Image(systemName: offer.recent ? "clock.arrow.circlepath" : "magnifyingglass")
                                .font(.scaled(13))
                                .foregroundStyle(Palette.muted)
                        }
                        Text(offer.key)
                            .font(.scaled(15, weight: index == 0 ? .medium : .regular))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                        if !offer.title.isEmpty {
                            Text(offer.title)
                                .font(.scaled(14))
                                .foregroundStyle(Palette.muted)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if offer.tab != nil {
                            // Already open: taking it goes to that tab.
                            Label("Switch to tab", systemImage: "square.on.square")
                                .labelStyle(.titleAndIcon)
                                .font(.scaled(12.5))
                                .foregroundStyle(Palette.muted)
                                .fixedSize()
                        } else {
                            // Into the field, not gone to: to go on typing
                            // from it, as in Safari.
                            Button {
                                Feel.tick()
                                fill(offer.search ? offer.key + " " : Address.pretty(offer.url))
                            } label: {
                                Image(systemName: "arrow.up.left")
                                    .font(.scaled(14, weight: .medium))
                                    .foregroundStyle(Palette.muted)
                                    .frame(width: 40, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Fill In")
                        }
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, offer.tab != nil ? 14 : 2)
                    .frame(height: 44)
                    .background(
                        // The box's corner less its padding: the two curves
                        // run side by side, not a tighter one inside a round one.
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(index == 0 ? Palette.wash : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(Glass(shape: RoundedRectangle(cornerRadius: 24, style: .continuous)))
    }
}

/// Where an address is typed: the pill's place on a narrow screen, inside the
/// toolbar's address box on a wide one (`space` nil). It takes the caret when
/// it's raised and gives it back when it's put away.
struct AddressField: View {
    @ObservedObject var browser: Browser
    /// Where the pill's shape is named, for the field to grow out of it; nil
    /// in the toolbar, whose box has a shape of its own.
    var space: Namespace.ID?

    @FocusState private var typing: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var shake: CGFloat = 0
    @State private var refused = false
    private var blank: Bool { browser.active?.isBlank ?? true }

    var body: some View {
        surface
            // The words are a line high and the field twice that: a tap
            // above or below them, with the keyboard away, did nothing.
            .contentShape(Rectangle())
            .onTapGesture { if browser.editing, !typing { typing = true } }
            .modifier(Shake(travel: shake))
            .animation(Motion.quick, value: browser.typed.isEmpty)
            // Always there, hidden while the pill shows.
            .onChange(of: browser.editing, initial: true) { _, _ in
                // An incoming link can close the field during its first layout.
                typing = browser.editing
                if browser.editing { selectAll() }
            }
            .onChange(of: browser.caretAsked) { _, _ in
                guard browser.editing else { return }
                if typing {
                    takeWords()
                } else {
                    typing = true
                    selectAll()
                }
            }
            // The keyboard's own dismiss key can end editing without a tap on
            // the backdrop. Return the empty page to its pill and shortcuts too.
            // A bookmark menu temporarily hides the keyboard but keeps focus.
            .onChange(of: typing) { _, focused in
                if focused { takeWords() }
                guard !focused, browser.editing, blank, browser.rail.on,
                      !browser.showingTabs, scenePhase == .active, !Keyboard.typing() else { return }
                browser.dismiss()
            }
            .onChange(of: browser.refusals) { _, _ in
                Feel.refuse()
                shake = 0
                refused = true
                withAnimation(.easeOut(duration: 0.5)) { shake = 1 }
            }
            .onChange(of: browser.typed) { _, _ in
                withAnimation(Motion.quick) { refused = false }
            }
    }

    /// What the field shows, made what `typed` says. After words entered with
    /// a Chinese keyboard, SwiftUI no longer passed ours on to the text field:
    /// cleared, it kept the old ones, drawn over the placeholder.
    private func takeWords() {
        DispatchQueue.main.async {
            guard browser.editing, let field = UIResponder.edgeBackFirstResponder() as? UITextField,
                  field.text != browser.typed else { return }
            field.unmarkText()
            field.text = browser.typed
        }
    }

    /// The address it opens on is selected, as in Safari: the first letter
    /// typed replaces it, and a tap places the caret to edit it instead.
    /// Done by the text field itself (select all), never through SwiftUI's
    /// selection binding: its indices come from the field's own copy of the
    /// text, and checking them against ours stopped the app (iOS 18 in build
    /// 6, every iOS in build 8). Text put in by code leaves the caret at its
    /// end, which is what Fill In wants.
    /// Only once the field has the caret: before, the focus change drops it.
    /// Sent to whatever has the caret: the field.
    private func selectAll() {
        DispatchQueue.main.async {
            guard browser.editing, !browser.typed.isEmpty else { return }
            UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
        }
    }

    @ViewBuilder private var surface: some View {
        if let space {
            input
                .padding(.leading, 20)
                .padding(.trailing, 10)
                .frame(height: 52)
                .background {
                    ZStack {
                        if blank { Breath(radius: 18) }
                        Glass(shape: RoundedRectangle(cornerRadius: 24, style: .continuous))
                            .overlay(refusal(RoundedRectangle(cornerRadius: 24, style: .continuous)))
                            .matchedGeometryEffect(id: "pill", in: space, isSource: browser.editing)
                    }
                }
        } else {
            input
                .padding(.leading, 16)
                .padding(.trailing, 6)
                .frame(height: 42)
                .overlay(refusal(Capsule()).allowsHitTesting(false))
        }
    }

    private func refusal<S: InsettableShape>(_ shape: S) -> some View {
        shape.strokeBorder(Color.red.opacity(refused ? 0.35 : 0), lineWidth: 1)
    }

    private var input: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .leading) {
                if browser.typed.isEmpty {
                    Text(browser.active?.isPrivate == true ? LocalizedStringKey("Private: search or enter an address") : LocalizedStringKey("Search or enter an address"))
                        .foregroundStyle(Palette.ink.opacity(0.3))
                }
                // What it guessed, after what you typed, in the selection's
                // grey: Go takes it, another letter replaces it.
                if let ending = browser.ending {
                    (Text(browser.typed).foregroundStyle(.clear)
                        + Text(ending).foregroundStyle(Palette.ink.opacity(0.4)))
                        .lineLimit(1)
                }
                TextField("", text: $browser.typed)
                    .textFieldStyle(.plain)
                    .foregroundStyle(Palette.ink)
                    .disabled(!browser.editing)
                    .focused($typing)
                    .keyboardType(.webSearch)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit { browser.submit() }
                    .accessibilityLabel("Search or enter an address")
            }
            .font(.scaled(16))

            if !browser.typed.isEmpty {
                Button {
                    browser.retype("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.scaled(16))
                        .foregroundStyle(Palette.faint)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }
        }
    }
}

/// A new tab stays empty until the user chooses bookmarks.
struct Start: View {
    @ObservedObject var browser: Browser
    @ObservedObject private var bookmarks = Bookmarks.shared

    var body: some View {
        if !bookmarks.startPages.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Bookmarks")
                    .font(.scaled(13, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .padding(.leading, 8)
                    .allowsHitTesting(false)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 12) {
                    ForEach(bookmarks.startPages) { page in
                        if let url = page.webURL { tile(page, url: url) }
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 8)
        }
    }

    private func tile(_ page: Bookmark, url: URL) -> some View {
        Button {
            Feel.tick()
            browser.take(Suggestion(key: url.absoluteString, title: page.title, url: url))
        } label: {
            VStack(spacing: 6) {
                SiteIcon(url: url, size: 30)
                    .frame(width: 58, height: 58)
                    .glass(RoundedRectangle(cornerRadius: 16, style: .continuous), interactive: false, else: Palette.wash)
                Text(page.title.isEmpty ? Address.host(url) : page.title)
                    .font(.scaled(11.5))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                withAnimation(Motion.quick) { bookmarks.toggleStartPage(page) }
            } label: {
                Label("Remove from Start Page", systemImage: "minus.circle")
            }
        }
    }
}
