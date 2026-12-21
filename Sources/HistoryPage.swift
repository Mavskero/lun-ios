import SwiftUI

struct HistoryDay: Identifiable {
    let id: Date
    var entries: [HistoryEntry]

    static func sections(_ entries: [HistoryEntry], matching query: String, site: String? = nil,
                         calendar: Calendar = .current) -> [HistoryDay] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var days: [HistoryDay] = []
        for entry in entries.reversed() {
            if let site, entry.domain.caseInsensitiveCompare(site) != .orderedSame { continue }
            guard needle.isEmpty || entry.label.localizedStandardContains(needle)
                    || entry.domain.localizedStandardContains(needle)
                    || entry.url.absoluteString.localizedStandardContains(needle)
                    || entry.search?.localizedStandardContains(needle) == true else { continue }
            let day = calendar.startOfDay(for: entry.date)
            if days.last?.id != day { days.append(HistoryDay(id: day, entries: [])) }
            days[days.count - 1].entries.append(entry)
        }
        return days
    }
}

/// Part of the tab switcher, so changing segments never presents a sheet.
struct HistoryPage: View {
    let browser: Browser
    @ObservedObject var history: History
    @State private var query = ""
    @State private var site: String?
    @State private var selection: Set<HistoryEntry.ID> = []
    @State private var confirmDelete = false
    @State private var confirmClear = false
    @FocusState private var searching: Bool
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let days = HistoryDay.sections(history.entries, matching: query, site: site, calendar: calendar)
        GeometryReader { geometry in
            let wide = geometry.size.width >= 600 && !textSize.isAccessibilitySize
            VStack(spacing: 0) {
                header(days, wide: wide)
                    .padding(.horizontal, 16)
                if days.isEmpty {
                    empty
                } else {
                    List {
                        ForEach(days) { day in
                            Section {
                                Text(day.id, format: .dateTime.year().month(.wide).day().weekday(.wide))
                                    .font(.scaled(15, weight: .semibold))
                                    .foregroundStyle(Palette.ink)
                                    .accessibilityAddTraits(.isHeader)
                                    .listRowInsets(EdgeInsets(top: 10, leading: 15, bottom: 10, trailing: 12))
                                    .listRowSeparator(.visible, edges: .bottom)
                                    .listRowBackground(cardBackground(top: true))
                                ForEach(day.entries) { entry in
                                    row(entry, wide: wide)
                                        .listRowInsets(EdgeInsets(top: 0, leading: 2, bottom: 0, trailing: 2))
                                        .listRowSeparator(.hidden)
                                        .listRowBackground(cardBackground(bottom: entry.id == day.entries.last?.id))
                                }
                            }
                            .listSectionSeparator(.hidden)
                        }
                    }
                    .listStyle(.insetGrouped)
                    .contentMargins(.top, 12, for: .scrollContent)
                    .contentMargins(.horizontal, 0, for: .scrollContent)
                    .listSectionSpacing(14)
                    .scrollContentBackground(.hidden)
                    .scrollDismissesKeyboard(.immediately)
                    .clipped()
                    .padding(.horizontal, 16)
                    .id([query, site ?? ""])
                }
            }
            .frame(maxWidth: 980, maxHeight: .infinity, alignment: .top)
            .frame(maxWidth: .infinity)
        }
        .tint(Palette.ink)
        .modifier(ClearHistoryDialog(browser: browser, isPresented: $confirmClear))
        .confirmationDialog("Delete \(selection.count) visits?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { remove(selection) }
        }
        .onChange(of: history.entries.count) { _, _ in
            if !selection.isEmpty { selection.formIntersection(history.entries.map(\.id)) }
        }
    }

    // The system's inset-grouped background can extend under the Duo's
    // camera rail. Keep the corners inside the same width as the search bar.
    private func cardBackground(top: Bool = false, bottom: Bool = false) -> some View {
        UnevenRoundedRectangle(topLeadingRadius: top ? 18 : 0, bottomLeadingRadius: bottom ? 18 : 0,
                               bottomTrailingRadius: bottom ? 18 : 0, topTrailingRadius: top ? 18 : 0)
            .fill(Palette.ground.opacity(0.92))
    }

    private func header(_ days: [HistoryDay], wide: Bool) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                if selection.isEmpty {
                    Text("History")
                        .font(.scaled(21, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    if wide { searchField.frame(maxWidth: 440).padding(.leading, 12) }
                    Spacer(minLength: 0)
                    Button {
                        searching = false
                        confirmClear = true
                    } label: {
                        Label("Clear History…", systemImage: "trash")
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                } else {
                    Button("Cancel") { selection.removeAll() }
                    Spacer(minLength: 0)
                    Text("\(selection.count) selected")
                        .font(.scaled(15, weight: .semibold))
                    Spacer(minLength: 0)
                    Button("Select All") {
                        selection = Set(days.flatMap { $0.entries.map(\.id) })
                    }
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Label("Delete", systemImage: "trash")
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                }
            }
            .font(.scaled(14, weight: .medium))
            .frame(minHeight: 44)
            if !wide {
                searchField
                    .disabled(!selection.isEmpty)
                    .opacity(selection.isEmpty ? 1 : 0.55)
            }
            if let site {
                Button {
                    self.site = nil
                    selection.removeAll()
                } label: {
                    HStack {
                        Text(verbatim: site).lineLimit(1)
                        Image(systemName: "xmark.circle.fill")
                    }
                    .font(.scaled(13, weight: .medium))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 34)
                    .background(.thinMaterial, in: Capsule())
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.ink)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Palette.muted)
            TextField("Search History", text: $query)
                .focused($searching)
                .submitLabel(.search)
                .onSubmit { searching = false }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Palette.muted)
                        .frame(width: 30, height: 38)
                }
                .accessibilityLabel("Clear Search")
            }
        }
        .font(.scaled(15))
        .padding(.horizontal, 13)
        .frame(minHeight: 40)
        .background(Palette.ground.opacity(0.76), in: Capsule())
    }

    private var empty: some View {
        VStack(spacing: 9) {
            let filtered = site != nil || !query.isEmpty
            Image(systemName: filtered ? "magnifyingglass" : "clock")
                .font(.system(size: 30, weight: .light))
            Text(filtered ? "No matching visits" : "No history yet")
                .font(.scaled(16, weight: .semibold))
                .foregroundStyle(Palette.ink)
            if !filtered {
                Text("Pages visited in private tabs are never saved here.")
                    .font(.scaled(13))
                    .multilineTextAlignment(.center)
            }
        }
        .foregroundStyle(Palette.muted)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { searching = false }
    }

    private func row(_ entry: HistoryEntry, wide: Bool) -> some View {
        let checked = selection.contains(entry.id)
        return HStack(spacing: 0) {
            Button { toggle(entry) } label: {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(checked ? Palette.ink : Palette.muted)
                    .frame(width: 40, height: 46)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("Select \(entry.label)"))
            .accessibilityAddTraits(checked ? .isSelected : [])
            Button {
                if selection.isEmpty { open(entry, privately: browser.active?.isPrivate == true) }
                else { toggle(entry) }
            } label: {
                HStack(spacing: wide ? 14 : 9) {
                    Text(entry.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                        .font(.scaled(13))
                        .foregroundStyle(Palette.muted)
                        .monospacedDigit()
                        .fixedSize()
                        .padding(.trailing, wide ? 14 : 0)
                    // Reading history must not contact sites for missing icons.
                    Mark(icon: Favicons.shared.cached(entry.url), letter: String(entry.domain.prefix(1)).uppercased(), size: 20)
                    let layout = wide ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                    layout {
                        Text(verbatim: entry.label)
                            .font(.scaled(14.5, weight: .medium))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                        Text(verbatim: entry.domain)
                            .font(.scaled(wide ? 14 : 12))
                            .foregroundStyle(Palette.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
                }
                .frame(minHeight: wide ? 46 : 58)
                .contentShape(Rectangle())
            }
            if selection.isEmpty {
                Menu {
                    Button { open(entry, privately: false) } label: { Label("Open in New Tab", systemImage: "plus.square") }
                    Button { open(entry, privately: true) } label: { Label("Open in Private Tab", systemImage: "eyeglasses") }
                    Button {
                        searching = false
                        query = ""
                        site = entry.domain
                    } label: { Label("More from this site", systemImage: "globe") }
                    Button { UIPasteboard.general.url = entry.url } label: { Label("Copy Link", systemImage: "link") }
                    Divider()
                    Button(role: .destructive) { remove([entry.id]) } label: { Label("Delete", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .semibold))
                        .rotationEffect(.degrees(90))
                        .frame(width: 40, height: 46)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More")
            }
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if selection.isEmpty {
                Button(role: .destructive) { remove([entry.id]) } label: { Label("Delete", systemImage: "trash") }
            }
        }
    }

    private func toggle(_ entry: HistoryEntry) {
        searching = false
        if !selection.insert(entry.id).inserted { selection.remove(entry.id) }
    }

    private func open(_ entry: HistoryEntry, privately: Bool) {
        searching = false
        Feel.tick()
        browser.openFromHistory(entry.url, privately: privately)
    }

    private func remove(_ ids: Set<HistoryEntry.ID>) {
        withAnimation(Motion.quick) {
            selection.removeAll()
            browser.deleteHistory(ids)
        }
    }
}
