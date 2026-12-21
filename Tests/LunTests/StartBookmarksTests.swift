import XCTest
@testable import Lun

@MainActor
final class StartBookmarksTests: XCTestCase {
    func testOnlyPickedWebpagesAppearEvenWithAnExistingLibrary() {
        let page = Bookmark(title: "Nested", url: "https://example.com/path")
        let folder = Bookmark(title: "Folder", url: nil, children: [page])
        let invalid = Bookmark(title: "Invalid", url: "not a URL")
        let other = Bookmark(title: "Other", url: "mailto:mail@example.com")
        let roots = [folder, invalid, other]
        XCTAssertTrue(Bookmarks.selected([], in: roots).isEmpty)
        XCTAssertEqual(Bookmarks.selected([folder.id, UUID(), invalid.id, other.id, page.id, page.id],
                                          in: roots), [page])
    }

    func testOrderLimitRenameAndRemoval() {
        var pages = (0..<10).map { Bookmark(title: "Page \($0)", url: "https://example.com/\($0)") }
        let selection = pages.reversed().map(\.id)
        XCTAssertEqual(Bookmarks.selected(selection, in: pages), Array(pages.reversed().prefix(8)))
        let picked = Bookmarks.selected(selection, in: pages).map(\.id)
        pages.removeLast()
        pages[8].title = "New title"
        let remaining = Bookmarks.selected(picked, in: pages)
        XCTAssertEqual(remaining.first?.title, "New title")
        XCTAssertEqual(remaining.count, 7)
        XCTAssertEqual(Bookmarks.selected(picked + [pages[0].id], in: pages).last, pages[0])
    }
}
