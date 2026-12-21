import WebKit
import XCTest
@testable import Lun

@MainActor
final class VideoSeekTests: XCTestCase {
    func testDragIsRelativeToTheOriginalPositionAndSpansTheWholeMovie() throws {
        let short = try XCTUnwrap(VideoTimeline(duration: 100, current: 35))
        let long = try XCTUnwrap(VideoTimeline(duration: 7200, current: 3600))
        XCTAssertEqual(short.target(dx: 100, width: 400), 60)
        XCTAssertEqual(short.target(dx: -100, width: 400), 10)
        XCTAssertEqual(long.target(dx: 200, width: 800), 5400)
        XCTAssertEqual(long.target(dx: -200, width: 800), 1800)
        XCTAssertTrue(long.label(at: 5400).contains("1:30:00 / 2:00:00   75%"))
        XCTAssertEqual(short.target(dx: 0, width: 400), 35)
    }

    func testBoundsAndNonSeekableMedia() throws {
        for duration in [Double.nan, .infinity, 0, -1] {
            XCTAssertNil(VideoTimeline(duration: duration, current: 2))
        }
        XCTAssertNil(VideoTimeline(duration: 100, current: .nan))
        let timeline = try XCTUnwrap(VideoTimeline(duration: 60, current: 20))
        XCTAssertEqual(timeline.target(dx: 390, width: 390), 60)
        XCTAssertEqual(timeline.target(dx: -320, width: 390), 0)
        XCTAssertEqual(timeline.target(dx: 200, width: 0), 20)
        XCTAssertEqual(timeline.target(dx: .nan, width: 900), 20)
    }

    func testVideoScriptSurvivesChangesToBlocking() {
        let tab = Tab()
        defer { tab.close() }
        let controller = tab.web.configuration.userContentController
        func installed() -> Int { controller.userScripts.filter { $0 === VideoSeek.script }.count }
        XCTAssertEqual(installed(), 1)
        Shield.shared.tune(controller, for: "example.com")
        XCTAssertEqual(installed(), 1)
        Shield.shared.apply(to: [controller])
        XCTAssertEqual(installed(), 1)
    }

    func testInlineSeekIsScopedToTheTouchedPlayerAndOneGesture() async throws {
        let tab = Tab()
        defer { tab.close() }
        let web = tab.web, seek = VideoSeek.shared
        web.frame = CGRect(x: 0, y: 0, width: 390, height: 720)
        web.loadHTMLString("""
            <!doctype html><meta name=viewport content="width=device-width,initial-scale=1">
            <video controls></video><video controls></video><button>Menu</button>
            """, baseURL: URL(string: "https://media.example/"))
        func evaluate(_ js: String) async throws -> Any? {
            try await web.evaluateJavaScript(js, in: nil, contentWorld: VideoSeek.world)
        }
        for _ in 0..<100 {
            if (try? await evaluate("document.querySelectorAll('video').length")) as? Int == 2 { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        _ = try await evaluate("""
            window.players = [...document.querySelectorAll('video')];
            for (const v of players) {
              Object.defineProperties(v, {
                currentTime: {value: 20, writable: true}, duration: {value: 100, writable: true},
                seekable: {value: {length: 1}}, currentSrc: {value: 'one', writable: true},
                getBoundingClientRect: {value: () => new DOMRect(10, 20, 320, 180)}
              });
            }
            true
            """)
        for hit in ["players[0], 80, 195", "players[0], 350, 100", "document.querySelector('button'), 90, 100"] {
            seek.beginTouch()
            _ = try await evaluate("lunInlineVideo(\(hit))")
            XCTAssertNil(seek.inlineSession)
        }
        _ = try await evaluate("lunInlineVideo(players[1], 90, 100)")
        let first = try XCTUnwrap(seek.inlineSession)
        XCTAssertNil(seek.session)
        XCTAssertEqual(try XCTUnwrap(first.inline).width, 320, accuracy: 1)
        seek.seek(first.timeline.target(dx: 80, width: 320), in: first)
        seek.seek(95, in: first)
        let after = try await evaluate("players.map(v => v.currentTime)") as? [Double]
        XCTAssertEqual(after, [20, 45])
        seek.beginTouch()
        _ = try await evaluate("lunInlineVideo(players[0], 90, 100)")
        let second = try XCTUnwrap(seek.inlineSession)
        _ = try await evaluate("players[0].currentSrc = 'two'")
        seek.seek(90, in: second)
        let replaced = try await evaluate("players[0].currentTime") as? Double
        XCTAssertEqual(replaced, 20)
        seek.beginTouch()
        _ = try await evaluate("players[0].duration = Infinity; lunInlineVideo(players[0], 90, 100)")
        XCTAssertNil(seek.inlineSession)
    }

    func testOnlyTheCurrentFullscreenVideoCanBeChanged() async throws {
        let tab = Tab()
        defer { tab.close() }
        let web = tab.web, seek = VideoSeek.shared
        web.loadHTMLString("<!doctype html><video></video>", baseURL: URL(string: "https://media.example/"))
        func evaluate(_ js: String) async throws -> Any? {
            try await web.evaluateJavaScript(js, in: nil, contentWorld: VideoSeek.world)
        }
        for _ in 0..<100 {
            if (try? await evaluate("!!document.querySelector('video')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        // Supply media properties in the isolated world so no codec or
        // network service is needed for the bridge and session checks.
        _ = try await evaluate("""
            window.v = document.querySelector('video');
            Object.defineProperties(v, {
              currentTime: {value: 20, writable: true}, duration: {value: 100, writable: true},
              seekable: {value: {length: 1}}
            });
            v.dispatchEvent(new Event('play'))
            """)
        XCTAssertNil(seek.session)
        _ = try await evaluate("v.dispatchEvent(new Event('webkitbeginfullscreen'))")
        let first = try XCTUnwrap(seek.session)
        XCTAssertTrue(first.web === web)
        seek.seek(45, in: first)
        let target = try await evaluate("v.currentTime") as? Double
        XCTAssertEqual(target, 45)
        _ = try await evaluate("v.dispatchEvent(new Event('webkitendfullscreen'))")
        XCTAssertNil(seek.session)
        _ = try await evaluate("v.dispatchEvent(new Event('webkitbeginfullscreen'))")
        let second = try XCTUnwrap(seek.session)
        XCTAssertNotEqual(first.token, second.token)
        seek.seek(90, in: first)
        let stale = try await evaluate("v.currentTime") as? Double
        XCTAssertEqual(stale, 45)
        _ = try await evaluate("v.duration = Infinity; v.dispatchEvent(new Event('durationchange'))")
        XCTAssertNil(seek.session)
    }
}
