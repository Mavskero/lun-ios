import WebKit
import XCTest
@testable import Lun

@MainActor
final class VideoSeekTests: XCTestCase {
    func testHalfScreenIsThirtyPercentagePointsOnEitherDisplay() {
        for height: CGFloat in [678, 669, 844, 393] {
            XCTAssertEqual(VideoGesture.level(from: 0.5, dy: -height / 2, height: height, percent: 30), 0.8, accuracy: 0.0001)
            XCTAssertEqual(VideoGesture.level(from: 0.5, dy: height / 2, height: height, percent: 30), 0.2, accuracy: 0.0001)
            XCTAssertEqual(VideoGesture.level(from: 0.5, dy: height / 4, height: height, percent: 10), 0.45, accuracy: 0.0001)
            XCTAssertEqual(VideoGesture.level(from: 0.8, dy: -height, height: height, percent: 30), 1)
            XCTAssertEqual(VideoGesture.level(from: 0.2, dy: height, height: height, percent: 30), 0)
            XCTAssertEqual(VideoGesture.level(from: 0.5, dy: -height / 2, height: height, percent: 0), 0.8, accuracy: 0.0001)
        }
        XCTAssertEqual(VideoGesture.level(from: 0.2, dy: 3, height: 0, percent: 30), 0.2)
        XCTAssertEqual(VideoGesture.level(from: 0.2, dy: .nan, height: 500, percent: 30), 0.2)
    }

    func testVerticalSidesUsePlayerCenterAndDoNotStealSeekOrAmbiguousSwipes() {
        let rect = CGRect(x: 340, y: 130, width: 360, height: 200)
        func action(_ x: CGFloat, _ y: CGFloat, from: CGFloat = 480,
                    vertical: Bool = true, seekable: Bool = true) -> VideoGesture? {
            VideoGesture.direction(CGPoint(x: x, y: y), startX: from, player: rect, seekable: seekable, vertical: vertical)
        }
        XCTAssertEqual(action(2, -20), .brightness)
        XCTAssertEqual(action(-1, 20, from: 551), .volume)
        XCTAssertEqual(action(1, 25, from: 525, seekable: false), .volume)
        XCTAssertNil(action(4, -25, vertical: false))
        XCTAssertEqual(action(-36, 2, vertical: false), .seek)
        XCTAssertNil(action(-36, 2, seekable: false))
        XCTAssertNil(action(12, 11))
        XCTAssertNil(action(0, 0))
    }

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
        seek.seek(try XCTUnwrap(first.timeline).target(dx: 80, width: 320), in: first)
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

    func testHoldRestoresTheTouchedPlayersRateOnReleasePauseAndFullscreenExit() async throws {
        let tab = Tab()
        defer { tab.close() }
        let web = tab.web, seek = VideoSeek.shared
        web.frame = CGRect(x: 0, y: 0, width: 390, height: 720)
        web.loadHTMLString("<!doctype html><video></video><video></video>",
                           baseURL: URL(string: "https://media.example/"))
        func evaluate(_ js: String) async throws -> Any? {
            try await web.evaluateJavaScript(js, in: nil, contentWorld: VideoSeek.world)
        }
        for _ in 0..<150 {
            if (try? await evaluate("document.querySelectorAll('video').length")) as? Int == 2 { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        _ = try await evaluate("""
            window.players = [...document.querySelectorAll('video')];
            for (const v of players) {
              Object.defineProperties(v, {
                paused: {value: false, writable: true}, ended: {value: false},
                playbackRate: {value: 1.25, writable: true}, currentTime: {value: 2},
                duration: {value: 100, writable: true}, seekable: {value: {length: 1}},
                readyState: {value: 2}, currentSrc: {value: 'one', writable: true},
                getBoundingClientRect: {value: () => new DOMRect(0, 0, 320, 180)}
              });
            }
            window.v = players[1];
            lunInlineVideo(v, 120, 110);
            """)
        func rates(_ expected: Double, line: UInt = #line) async throws {
            let values = try await evaluate("players.map(v => v.playbackRate)") as? [Double]
            XCTAssertEqual(values, [1.25, expected], line: line)
        }
        let first = try XCTUnwrap(seek.inlineSession)
        XCTAssertTrue(first.playing)
        seek.boost(true, in: first)
        try await rates(3)
        seek.beginTouch()
        seek.boost(false, in: first)
        try await rates(1.25)
        _ = try await evaluate("lunInlineVideo(v, 110, 100)")
        let second = try XCTUnwrap(seek.inlineSession)
        seek.boost(true, in: second)
        seek.boost(false, in: first)
        try await rates(3)
        _ = try await evaluate("v.paused = true; v.dispatchEvent(new Event('pause'))")
        try await rates(1.25)
        seek.boost(true, in: second)
        try await rates(1.25)
        _ = try await evaluate("v.paused = false; v.dispatchEvent(new Event('webkitbeginfullscreen'))")
        let full = try XCTUnwrap(seek.session)
        seek.boost(true, in: full)
        try await rates(3)
        _ = try await evaluate("v.dispatchEvent(new Event('webkitendfullscreen'))")
        try await rates(1.25)
        _ = try await evaluate("lunInlineVideo(v, 110, 100)")
        let fresh = try XCTUnwrap(seek.inlineSession)
        seek.boost(true, in: fresh)
        _ = try await evaluate("v.playbackRate = 1.5")
        seek.boost(false, in: fresh)
        try await rates(1.5)
        _ = try await evaluate("v.duration = Infinity; lunInlineVideo(v, 110, 100)")
        let live = try XCTUnwrap(seek.inlineSession)
        XCTAssertNil(live.timeline)
        seek.boost(true, in: live)
        try await rates(1.5)
    }
}
