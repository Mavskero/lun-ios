import XCTest
import WebKit
@testable import Lun

@MainActor
final class BrowsingHistoryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func directory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testPrivateVisitsNeverReachTimelineCompletionOrDisk() throws {
        let folder = try directory()
        let history = History(directory: folder)
        let flagged = Tab(isPrivate: true)
        let ephemeral = Tab(configuration: Web.configuration(private: true))
        defer { flagged.close(); ephemeral.close() }
        for tab in [flagged, ephemeral] {
            XCTAssertTrue(tab.isPrivate)
            XCTAssertFalse(tab.web.configuration.websiteDataStore.isPersistent)
            let source = URL(string: "https://secret.example/typed")!
            history.record(URL(string: "https://www.google.com/search?q=confidential")!, title: "private",
                           in: tab, typed: (source, now), at: now)
            history.record(URL(string: "https://secret.example/page")!, title: "private", in: tab)
        }
        history.flushIfNeeded()
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertTrue(history.searches(for: "conf").isEmpty)
        XCTAssertTrue(history.suggestions(for: "secret").isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    func testRepeatedVisitsHaveDistinctIDsAndDeleteOnlyTheSelectedOccurrence() throws {
        let folder = try directory()
        let history = History(directory: folder)
        let tab = Tab()
        defer { tab.close() }
        let first = URL(string: "https://example.org/view?id=1")!
        let second = URL(string: "https://example.org/view?id=2#section")!
        let a = try XCTUnwrap(history.record(first, title: "First", in: tab, at: now))
        let b = try XCTUnwrap(history.record(second, title: "", in: tab, at: now.addingTimeInterval(1)))
        let c = try XCTUnwrap(history.record(first, title: "Again", in: tab, at: now.addingTimeInterval(2)))
        XCTAssertNotEqual(a, c)
        history.fillTitle("Second", for: b)
        history.flushIfNeeded()
        let reloaded = History(directory: folder)
        XCTAssertEqual(reloaded.entries.map(\.url), [first, second, first])
        XCTAssertEqual(reloaded.entries.map(\.title), ["First", "Second", "Again"])
        reloaded.remove([a, c])
        reloaded.fillTitle("Already removed", for: c)
        let kept = History(directory: folder)
        XCTAssertEqual(kept.entries.map(\.id), [b])
        XCTAssertEqual(kept.suggestions(for: "example.org/view").first?.url, second)
        kept.remove([b])
        XCTAssertTrue(kept.suggestions(for: "example").isEmpty)
        XCTAssertFalse(kept.visited(site: "example.org"))
        XCTAssertTrue(History(directory: folder).entries.isEmpty)
    }

    func testPrivateVisitCannotUpdateANormalVisitToTheSamePage() throws {
        let folder = try directory()
        let publicTab = Tab(), privateTab = Tab(isPrivate: true)
        defer { publicTab.close(); privateTab.close() }
        let history = History(directory: folder)
        let url = URL(string: "https://example.org/p")!
        history.record(url, title: "Public", in: publicTab, at: now)
        history.flushIfNeeded()
        let file = folder.appendingPathComponent("history.json")
        let old = try Data(contentsOf: file)
        XCTAssertNil(history.record(url, title: "Private title", in: privateTab, at: now.addingTimeInterval(50)))
        history.flushIfNeeded()
        XCTAssertEqual(try Data(contentsOf: file), old)
        XCTAssertEqual(history.entries.map(\.title), ["Public"])
        XCTAssertEqual(history.entries.map(\.date), [now])
    }

    func testRedirectAndSearchUseOneRealRowAndClearTheirSuggestions() throws {
        let history = History(directory: try directory())
        let tab = Tab()
        defer { tab.close() }
        let old = URL(string: "https://older.example/news")!
        let destination = URL(string: "https://example.org/path?q=1")!
        let typed = URL(string: "https://redirect.example")!
        let result = URL(string: "https://www.google.com/search?q=morning+train")!
        history.record(old, title: "Earlier", in: tab, at: now.addingTimeInterval(-1))
        history.record(destination, title: "Arrived", in: tab, typed: (typed, now), at: now)
        history.record(result, title: "Search", in: tab, at: now.addingTimeInterval(1))
        XCTAssertEqual(history.entries.map(\.url), [old, destination, result])
        XCTAssertEqual(history.searches(for: "morning"), ["morning train"])
        XCTAssertTrue(history.visited(site: "redirect.example"))
        XCTAssertFalse(history.visited(site: "www.google.com"))
        history.forget(since: now)
        XCTAssertEqual(history.entries.map(\.url), [old])
        XCTAssertTrue(history.searches(for: "morning").isEmpty)
        XCTAssertFalse(history.visited(site: "redirect.example"))
        history.forget()
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertTrue(history.suggestions(for: "older").isEmpty)
    }

    func testRestoringAnOpenTabDoesNotRecreateADeletedVisit() throws {
        let history = History(directory: try directory())
        let tab = Tab()
        defer { tab.close() }
        let url = URL(string: "https://example.org/restored")!
        let original = try XCTUnwrap(history.record(url, title: "Original", in: tab))
        history.remove([original])
        tab.restore(url, title: "Original", fromSession: true)
        XCTAssertNil(history.record(url, title: "Restored", in: tab))
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertNotNil(history.record(url, title: "Revisited", in: tab))
        XCTAssertEqual(history.entries.map(\.title), ["Revisited"])
        history.flushIfNeeded()
    }

    func testClockChangeDoesNotDuplicateDaySections() throws {
        let history = History(directory: try directory())
        let tab = Tab()
        defer { tab.close() }
        let page = URL(string: "https://example.org/")!
        let yesterday = now.addingTimeInterval(-86400)
        history.record(page, title: "Morning", in: tab, at: yesterday)
        history.record(page, title: "Today", in: tab, at: now)
        history.record(page, title: "Corrected", in: tab, at: yesterday.addingTimeInterval(1))
        let days = HistoryDay.sections(history.entries, matching: "")
        XCTAssertEqual(days.map { $0.entries.map(\.title) }, [["Today"], ["Corrected", "Morning"]])
        XCTAssertEqual(history.suggestions(for: "example").first?.title, "Today")
        history.flushIfNeeded()
    }

    func testGroupByLocalDayWithNewestFirstAndSearchAcrossDomains() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 28800)!
        let start = calendar.startOfDay(for: now)
        let first = HistoryEntry(url: URL(string: "https://one.example/a")!, title: "Old", date: start.addingTimeInterval(-1))
        let a = HistoryEntry(url: URL(string: "https://two.example/b")!, title: "图书馆", date: start)
        let b = HistoryEntry(url: URL(string: "https://two.example/xyz")!, title: "New", date: start)
        let all = [first, a, b]
        let groups = HistoryDay.sections(all, matching: "", calendar: calendar)
        XCTAssertEqual(groups.map(\.entries), [[b, a], [first]])
        XCTAssertEqual(groups.first?.id, start)
        XCTAssertEqual(HistoryDay.sections(all, matching: " 图书 ").first?.entries, [a])
        XCTAssertEqual(HistoryDay.sections(all, matching: "XYZ").first?.entries, [b])
        XCTAssertEqual(HistoryDay.sections(all, matching: "EXAMPLE", site: "one.example").first?.entries, [first])
        XCTAssertTrue(HistoryDay.sections(all, matching: "two", site: "one.example").isEmpty)
    }

    func testImportLegacyOmitsSyntheticHomesAndDoesNotInventDates() throws {
        let folder = try directory()
        let places = """
        [{"url":"https://example.org/","title":"","key":"example.org","count":6,"last":100},
         {"url":"https://example.org/story","title":"Story","key":"example.org/story","count":6,"last":100}]
        """
        try Data(places.utf8).write(to: folder.appendingPathComponent("history.json"))
        let file = folder.appendingPathComponent("searches.json")
        try JSONEncoder().encode([Searched(words: "night sky", count: 2, last: now)]).write(to: file)
        let history = History(directory: folder)
        XCTAssertEqual(history.entries.map(\.title), ["Story"])
        XCTAssertEqual(history.searches(for: "night"), ["night sky"])
        history.flushIfNeeded()
        history.forget()
        let fresh = History(directory: folder)
        XCTAssertTrue(fresh.entries.isEmpty)
        XCTAssertTrue(fresh.searches(for: "night").isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testInternalSchemesAreRejectedAndCredentialsNotStored() throws {
        let folder = try directory()
        let history = History(directory: folder)
        let tab = Tab()
        defer { tab.close() }
        for address in ["about:blank", "file:///tmp/sample", "data:text/plain,hello", "httpx://example.org"] {
            history.record(URL(string: address)!, title: "", in: tab)
        }
        history.record(URL(string: "https://user:pass@example.org/path?id=4")!, title: "Page", in: tab)
        XCTAssertEqual(history.entries.map(\.url.absoluteString), ["https://example.org/path?id=4"])
        history.flushIfNeeded()
    }
}
