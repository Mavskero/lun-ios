import Foundation

// Where you have been, ranked by how often and how lately — the same rule as
// the Mac, because it is the rule that makes three letters enough.

struct Suggestion: Identifiable, Equatable {
    let key: String
    let title: String
    let url: URL
    /// A tab already open on it: taking it goes there.
    var tab: UUID? = nil
    /// Words the search engine proposed, not a place from history.
    var search = false
    /// Words searched before, from history, rather than proposed now.
    var recent = false
    var id: String { (tab != nil ? "tab:" : search ? "search:" : "") + key }
}

private struct Visit: Codable {
    var url: String
    var key: String
    var title: String
    var count: Int
    var last: Date
}

/// Words searched for, kept apart from the places: every results page is
/// one place to `Address.pretty` (google.com/search), so the words were
/// lost and the same search had to be typed out whole again.
struct Searched: Codable, Equatable {
    var words: String
    var count: Int
    var last: Date
}

/// One successful top-level visit. Search terms and the address before a
/// redirect contribute to completion but do not create extra rows.
struct HistoryEntry: Codable, Identifiable, Equatable {
    let id: UUID
    let url: URL
    var title: String
    let date: Date
    let search: String?
    let typed: URL?
    /// Older versions stored a single aggregate per address.
    let previousCount: Int?

    init(url: URL, title: String, date: Date, search: String? = nil, typed: URL? = nil, previousCount: Int? = nil) {
        self.id = UUID()
        self.url = url
        self.title = title
        self.date = date
        self.search = search
        self.typed = typed
        self.previousCount = previousCount
    }

    var label: String { title.isEmpty ? (search ?? Address.pretty(url)) : title }
    var domain: String { url.host() ?? Address.host(url) }
}

@MainActor
final class History: ObservableObject {
    private var visits: [String: Visit] = [:]
    private var searched: [String: Searched] = [:]
    private var previousSearches: [Searched] = []
    @Published private(set) var entries: [HistoryEntry] = []

    private let file: URL
    private let searchesFile: URL
    private let writer = DispatchQueue(label: "Lun.History", qos: .utility)
    private var saving: DispatchWorkItem?

    init(directory: URL = Store.folder) {
        file = directory.appendingPathComponent("history.json")
        searchesFile = directory.appendingPathComponent("searches.json")
        load()
    }

    /// Use the tab that finished navigating, even when a different tab or
    /// a different segment of the switcher is in front.
    @discardableResult
    func record(_ url: URL, title: String, in tab: Tab,
                typed: (url: URL, at: Date)? = nil, at date: Date = Date()) -> HistoryEntry.ID? {
        guard !tab.isPrivate, !tab.consumeRestoration(of: url), let url = Self.webAddress(url) else { return nil }
        let alias = typed.flatMap { source -> URL? in
            guard Self.keeps(typed: source.url, for: url, after: date.timeIntervalSince(source.at)) else { return nil }
            return Self.webAddress(source.url)
        }
        let item = HistoryEntry(url: url, title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                date: date, search: Engine.words(in: url, custom: Prefs.shared.customEngine), typed: alias)
        if let last = entries.last, last.date > date {
            // A clock correction must not split a day into duplicate sections.
            let position = entries.firstIndex { $0.date > date } ?? entries.endIndex
            entries.insert(item, at: position)
            rebuild()
        } else {
            entries.append(item)
            index(item)
        }
        save()
        return item.id
    }

    /// WebKit sometimes supplies the title just after didFinish. Bind the
    /// update to the exact visit, even if the URL was opened in two tabs.
    func fillTitle(_ title: String, for id: HistoryEntry.ID) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let position = entries.lastIndex(where: { $0.id == id }),
              entries[position].title.isEmpty else { return }
        entries[position].title = title
        let entry = entries[position]
        for url in [entry.url, entry.typed].compactMap({ $0 }) {
            let key = Address.pretty(url).lowercased()
            if visits[key]?.last == entry.date { visits[key]?.title = title }
        }
        save()
    }

    private static func webAddress(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host()?.isEmpty == false else { return nil }
        guard url.user != nil || url.password != nil else { return url }
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.user = nil
        parts?.password = nil
        return parts?.url
    }

    private func index(_ item: HistoryEntry) {
        if let words = item.search {
            let key = words.lowercased()
            var seen = searched[key] ?? Searched(words: words, count: 0, last: item.date)
            seen.words = words
            seen.count += 1
            seen.last = item.date
            searched[key] = seen
        } else {
            index(item.url, title: item.title, date: item.date, count: item.previousCount ?? 1)
        }
        if let alias = item.typed { index(alias, title: item.title, date: item.date) }
    }

    /// Searches made before that what is typed starts, or starts a word of.
    func searches(for typed: String, limit: Int = 3) -> [String] {
        History.searches(Array(searched.values), for: typed, limit: limit, now: Date())
    }

    static func searches(_ list: [Searched], for typed: String, limit: Int, now: Date) -> [String] {
        let needle = typed.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return [] }
        return list
            .compactMap { search -> (String, Double)? in
                let lower = search.words.lowercased()
                let rank: Double
                if lower.hasPrefix(needle) {
                    rank = 6
                } else if needle.count >= 2, lower.contains(" " + needle) {
                    rank = 2
                } else {
                    return nil
                }
                let days = max(0, now.timeIntervalSince(search.last) / 86_400)
                return (search.words, rank + Double(search.count) * exp(-days / 30))
            }
            .sorted { $0.1 == $1.1 ? $0.0.count < $1.0.count : $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }

    private func index(_ url: URL, title: String, date: Date, count: Int = 1) {
        let key = Address.pretty(url).lowercased()
        guard !key.isEmpty else { return }
        if key.contains("/") {
            // The synthetic home page belongs only in address completion.
            let root = Address.host(url).lowercased()
            var home = visits[root] ?? Visit(
                url: "https://" + root + "/", key: root, title: "", count: 0, last: date
            )
            home.count += count
            home.last = date
            visits[root] = home
        }
        var seen = visits[key] ?? Visit(url: url.absoluteString, key: key, title: "", count: 0, last: date)
        seen.url = url.absoluteString
        seen.count += count
        seen.last = date
        if !title.isEmpty { seen.title = title }
        visits[key] = seen
    }

    /// An address typed that the site answered from another one, twitter.com
    /// from x.com, is a place too, as Chrome keeps it: otherwise only the
    /// site it went to was ever here, and "tw" never became twitter.com
    /// again. Only soon after it was typed, while the page that came in is
    /// still the one it asked for.
    static func keeps(typed: URL, for landed: URL, after seconds: TimeInterval) -> Bool {
        guard typed.scheme?.hasPrefix("http") == true, seconds < 30 else { return false }
        return Address.host(typed).lowercased() != Address.host(landed).lowercased()
    }

    /// Whether you have been to the site, any page of it: an address typed
    /// to it that can't be found is worth another go (DNSRetry).
    func visited(site host: String) -> Bool {
        let host = host.lowercased()
        return visits[host.hasPrefix("www.") ? String(host.dropFirst(4)) : host] != nil
    }

    func suggestions(for typed: String, limit: Int = 3) -> [Suggestion] {
        let needle = strip(typed)
        // An empty field proposes nothing.
        guard !needle.isEmpty else { return [] }

        let now = Date()
        return visits.values
            .compactMap { visit -> (Suggestion, Double)? in
                guard let rank = rank(visit.key, against: needle),
                      let url = URL(string: visit.url)
                else { return nil }
                let front = visit.key.contains("/") ? 0.0 : 1.5
                return (
                    Suggestion(key: visit.key, title: visit.title, url: url),
                    rank + frecency(visit, now: now) + front
                )
            }
            .sorted { $0.1 == $1.1 ? $0.0.key.count < $1.0.key.count : $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }

    /// The rest of the place `typed` starts, in grey after the caret. From
    /// one letter, as on the Mac: only the top place, and only a whole
    /// site, so "b" opens the site visited most that starts with it and
    /// never a page deep inside one. From two, the first place that starts
    /// with it.
    func completion(for typed: String, among options: [Suggestion]) -> String? {
        let lower = typed.lowercased()
        guard !lower.isEmpty else { return nil }
        let single = lower.count == 1
        guard let hit = options.prefix(single ? 1 : options.count).first(where: { $0.key.hasPrefix(lower) })
        else { return nil }
        let rest = String(hit.key.dropFirst(lower.count))
        if single, hit.key.contains("/") || Address.url(from: typed + rest) == nil { return nil }
        return rest.isEmpty ? nil : rest
    }

    func remove(_ ids: Set<HistoryEntry.ID>) {
        guard !ids.isEmpty else { return }
        entries.removeAll { ids.contains($0.id) }
        rebuild()
        flush()
    }

    func forget(since moment: Date? = nil) {
        if let moment {
            entries.removeAll { $0.date >= moment }
            previousSearches.removeAll { $0.last >= moment }
        } else {
            entries.removeAll()
            previousSearches.removeAll()
        }
        rebuild()
        flush()
    }

    private func rebuild() {
        visits.removeAll(keepingCapacity: true)
        searched = Dictionary(previousSearches.map { ($0.words.lowercased(), $0) }, uniquingKeysWith: { $1 })
        for item in entries { index(item) }
    }

    private func rank(_ key: String, against needle: String) -> Double? {
        if key.hasPrefix(needle) { return 6 }
        let host = key.split(separator: "/").first.map(String.init) ?? key
        if let dot = host.range(of: "."), host[dot.upperBound...].hasPrefix(needle) { return 3 }
        if needle.count >= 2, host.contains(needle) { return 2 }
        return nil
    }

    private func frecency(_ visit: Visit, now: Date) -> Double {
        let days = max(0, now.timeIntervalSince(visit.last) / 86_400)
        return Double(visit.count) * exp(-days / 30)
    }

    private func strip(_ typed: String) -> String {
        var text = typed.trimmingCharacters(in: .whitespaces).lowercased()
        for scheme in ["https://", "http://"] where text.hasPrefix(scheme) {
            text = String(text.dropFirst(scheme.count))
        }
        if text.hasPrefix("www.") { text = String(text.dropFirst(4)) }
        return text
    }

    private struct Archive: Codable {
        let entries: [HistoryEntry]
        let previousSearches: [Searched]
    }

    private func load() {
        let decoder = JSONDecoder()
        let data = try? Data(contentsOf: file)
        if let data, let archive = try? decoder.decode(Archive.self, from: data) {
            entries = archive.entries
            previousSearches = archive.previousSearches
        } else {
            // Older completion files have neither individual timestamps nor
            // URLs for searches. Preserve only the last known real page.
            if let data, let list = try? decoder.decode([Visit].self, from: data) {
                entries = list.compactMap { place in
                    guard !place.title.isEmpty || place.key.contains("/"),
                          let raw = URL(string: place.url), let url = Self.webAddress(raw) else { return nil }
                    return HistoryEntry(url: url, title: place.title, date: place.last, previousCount: place.count)
                }.sorted { $0.date < $1.date }
            }
            if let words = try? Data(contentsOf: searchesFile) {
                previousSearches = (try? decoder.decode([Searched].self, from: words)) ?? []
            }
        }
        rebuild()
    }

    private func save() {
        guard saving == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.flush(wait: false) }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    func flushIfNeeded() {
        if saving != nil { flush() }
    }

    /// Keep writes ordered so a pending save can never restore a removed
    /// visit. One atomic file holds both visits and the old search phrases.
    private func flush(wait: Bool = true) {
        saving?.cancel()
        saving = nil
        let archive = Archive(entries: entries, previousSearches: previousSearches)
        let write: @Sendable () -> Void = { [file, searchesFile] in
            guard let data = try? JSONEncoder().encode(archive),
                  (try? data.write(to: file, options: .atomic)) != nil else { return }
            try? FileManager.default.removeItem(at: searchesFile)
        }
        if wait { writer.sync(execute: write) }
        else { writer.async(execute: write) }
    }
}
