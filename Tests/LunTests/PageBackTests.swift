import WebKit
import XCTest
@testable import Lun

@MainActor
final class PageBackTests: XCTestCase {
    // Commit the page but hold an image open indefinitely. This exercises
    // the real WebKit loading flag and history without network requests.
    private final class Pages: NSObject, WKURLSchemeHandler {
        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
            guard let url = task.request.url, url.path != "/slow" else { return }
            let image = url.path == "/b" ? "<img src='lun-test://example/slow'>" : ""
            let html = Data("<!doctype html><title>\(url.path)</title><p>Ready</p>\(image)".utf8)
            task.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: html.count, textEncodingName: "utf-8"))
            task.didReceive(html)
            task.didFinish()
        }

        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out waiting for WebKit")
        throw CancellationError()
    }

    private func loadingPage(withHistory: Bool) async throws -> Tab {
        let config = Web.configuration(private: true)
        config.setURLSchemeHandler(Pages(), forURLScheme: "lun-test")
        let tab = Tab(configuration: config, isPrivate: true)
        if withHistory {
            tab.go(to: try XCTUnwrap(URL(string: "lun-test://example/a")))
            try await waitFor { tab.web.title == "/a" && !tab.web.isLoading }
        }
        tab.go(to: try XCTUnwrap(URL(string: "lun-test://example/b")))
        try await waitFor { tab.web.title == "/b" && tab.web.isLoading }
        return tab
    }

    func testFirstSwipeStopsSecondReturns() async throws {
        let tab = try await loadingPage(withHistory: true)
        defer { tab.close() }
        let stop = try XCTUnwrap(tab.pageBackStep())
        XCTAssertTrue(tab.web.isLoading, "recognizing a drag must not stop the load")
        stop()
        try await waitFor { !tab.web.isLoading }
        XCTAssertEqual(tab.web.url?.path, "/b")
        XCTAssertTrue(tab.web.canGoBack)
        try XCTUnwrap(tab.pageBackStep())()
        try await waitFor { tab.web.title == "/a" && !tab.web.isLoading }
        XCTAssertTrue(tab.web.canGoForward)
    }

    func testLoadingFirstPageConsumesTheSwipeBeforeClosingATab() async throws {
        let tab = try await loadingPage(withHistory: false)
        defer { tab.close() }
        try XCTUnwrap(tab.pageBackStep())()
        try await waitFor { !tab.web.isLoading }
        XCTAssertEqual(tab.web.url?.path, "/b")
        XCTAssertNil(tab.pageBackStep())
    }

    func testFinishingDuringSwipeDoesNotTurnStopIntoBack() async throws {
        let tab = try await loadingPage(withHistory: true)
        defer { tab.close() }
        let step = try XCTUnwrap(tab.pageBackStep())
        tab.stop()
        try await waitFor { !tab.web.isLoading }
        step()
        XCTAssertFalse(tab.web.isLoading)
        XCTAssertEqual(tab.web.url?.path, "/b")
    }
}
