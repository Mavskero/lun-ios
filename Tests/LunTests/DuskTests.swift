import XCTest
import WebKit
@testable import Lun

// Dark pages (Dusk.swift): which pages get the script, what a site's switch
// keeps, and how a picture of a page is read. Each test has defaults of its
// own, so nothing here reaches the app's.
@MainActor
final class DuskTests: XCTestCase {
    private var suite = ""
    private var store = UserDefaults.standard

    override func setUp() async throws {
        suite = "DuskTests." + UUID().uuidString
        store = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        store.removePersistentDomain(forName: suite)
    }

    /// On, and Lun dark: the only state in which anything is darkened.
    private func dusk() -> Dusk {
        let dusk = Dusk(store: store)
        dusk.on = true
        dusk.dark = true
        return dusk
    }

    func testHostsAreKeptWithoutWwwAndOnlyForTheWeb() {
        XCTAssertEqual(Dusk.host(of: URL(string: "https://www.Example.com/a?b")), "example.com")
        XCTAssertEqual(Dusk.host(of: URL(string: "http://news.ycombinator.com/")), "news.ycombinator.com")
        XCTAssertEqual(Dusk.host(of: URL(string: "https://www2.example.com")), "www2.example.com")
        XCTAssertNil(Dusk.host(of: URL(string: "about:blank")))
        XCTAssertNil(Dusk.host(of: URL(string: "file:///tmp/a.html")))
        XCTAssertNil(Dusk.host(of: nil))
    }

    func testOffByDefaultAndKeptUnderTheMacsKey() {
        XCTAssertFalse(Dusk(store: store).on)
        Dusk(store: store).on = true
        XCTAssertTrue(store.bool(forKey: "pages.dusk"))
        XCTAssertTrue(Dusk(store: store).on)
    }

    func testEngineChoicePersistsAndSharesTheLightPagePolicy() throws {
        let dusk = dusk()
        dusk.saw("example.com", dark: false)
        XCTAssertEqual(dusk.engine, .lun)
        XCTAssertFalse(dusk.update(for: "example.com").contains("Dark Reader v"))
        let revision = dusk.revision
        dusk.engine = .darkReader
        dusk.engine = .darkReader
        XCTAssertEqual(dusk.revision, revision + 1)
        XCTAssertEqual(Dusk(store: store).engine, .darkReader)
        XCTAssertTrue(dusk.update(for: "example.com").contains("Dark Reader v"))
        dusk.saw("dark.example", dark: true)
        XCTAssertNil(dusk.script(for: "dark.example"))
        dusk.choose(false, for: "example.com", native: false)
        XCTAssertNil(dusk.script(for: "example.com"))
        dusk.dark = false
        XCTAssertNil(dusk.script(for: "light.example", light: true))
        store.set("unknown", forKey: "pages.dusk.engine")
        XCTAssertEqual(Dusk(store: store).engine, .lun)
    }

    func testDarkReaderChangesLiveStylesAndSwitchesWithoutReloading() async throws {
        let dusk = dusk()
        dusk.engine = .darkReader
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(WKUserScript(
            source: try XCTUnwrap(dusk.documentScript(for: "light.example")),
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Dusk.world))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700), configuration: config)
        web.overrideUserInterfaceStyle = .dark
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first
        window?.insertSubview(web, at: 0)
        defer { web.removeFromSuperview() }
        func check(_ expression: String) async throws {
            for _ in 0..<80 {
                if (try? await web.evaluateJavaScript(expression, in: nil, contentWorld: Dusk.world)) as? Bool == true { return }
                try await Task.sleep(for: .milliseconds(40))
            }
            let state = try? await web.evaluateJavaScript("window.__lunDusk?.state()", in: nil, contentWorld: Dusk.world)
            XCTFail("Timed out waiting for \(expression), state \(String(describing: state))")
        }
        web.loadHTMLString("<!doctype html><style>body{background:white;color:black}</style><body>Sample</body>",
                           baseURL: URL(string: "https://light.example/"))
        try await check("document.body && DarkReader.isEnabled() && getComputedStyle(document.body).backgroundColor !== 'rgb(255, 255, 255)'")
        dusk.saw("light.example", dark: false)
        let isolated = try await web.evaluateJavaScript("typeof window.DarkReader === 'undefined'")
        XCTAssertEqual(isolated as? Bool, true)
        _ = try await web.evaluateJavaScript("document.body.insertAdjacentHTML('beforeend','<div id=live style=\"background:white\">New</div>')")
        try await check("getComputedStyle(document.getElementById('live')).backgroundColor !== 'rgb(255, 255, 255)'")
        dusk.engine = .lun
        _ = try await web.evaluateJavaScript(dusk.update(for: "light.example"), in: nil, contentWorld: Dusk.world)
        try await check("!DarkReader.isEnabled() && !document.querySelector('.darkreader') && __lunDusk.state().mode === 'colours'")
        dusk.engine = .darkReader
        _ = try await web.evaluateJavaScript(dusk.update(for: "light.example"), in: nil, contentWorld: Dusk.world)
        try await check("DarkReader.isEnabled() && __lunDusk.state().mode === 'darkReader' && getComputedStyle(document.documentElement).filter === 'none'")
        _ = try await web.evaluateJavaScript(Dusk.letGo, in: nil, contentWorld: Dusk.world)
        try await check("!DarkReader.isEnabled() && !document.querySelector('.darkreader') && getComputedStyle(document.body).backgroundColor === 'rgb(255, 255, 255)'")
    }

    func testAutomaticEnginesPreserveANativelyDarkFirstVisit() async throws {
        for engine in [Dusk.Engine.lun, .darkReader] {
            let dusk = dusk()
            dusk.engine = engine
            dusk.saw("mixed.example", dark: false)
            let config = WKWebViewConfiguration()
            config.userContentController.addUserScript(WKUserScript(
                source: try XCTUnwrap(dusk.documentScript(for: "mixed.example")),
                injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Dusk.world))
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700), configuration: config)
            web.overrideUserInterfaceStyle = .dark
            let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first
            window?.insertSubview(web, at: 0)
            defer { web.removeFromSuperview() }
            web.loadHTMLString("<!doctype html><style>html,body{background:#121820;color:white}</style><body>Dark</body>",
                               baseURL: URL(string: "https://mixed.example/night"))
            var native = false
            for _ in 0..<120 {
                native = (try? await web.evaluateJavaScript("""
                    window.__lunDusk?.state().native === true && !__lunDusk.state().shown &&
                    getComputedStyle(document.body).backgroundColor === 'rgb(18, 24, 32)' &&
                    !document.querySelector('.darkreader')
                    """, in: nil, contentWorld: Dusk.world)) as? Bool == true
                if native { break }
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTAssertTrue(native, "\(engine) must leave this document's native background alone")
        }
    }

    func testNothingWhileOffOrWhileLunIsLight() {
        let dusk = Dusk(store: store)
        dusk.saw("example.com", dark: false)
        dusk.dark = true
        XCTAssertFalse(dusk.wanted("example.com"), "off")
        XCTAssertNil(dusk.script(for: "example.com"))
        XCTAssertFalse(dusk.unsure("example.com"))
        dusk.on = true
        dusk.dark = false
        XCTAssertFalse(dusk.wanted("example.com"), "light")
        XCTAssertNil(dusk.script(for: "example.com", light: true))
        XCTAssertFalse(dusk.unsure("example.com"))
        XCTAssertEqual(dusk.update(for: "example.com"), Dusk.letGo)
    }

    func testFirstVisitMeasuresBeforePaintWithoutForcingEitherTheme() throws {
        let dusk = dusk()
        XCTAssertTrue(dusk.unsure("example.com"))
        XCTAssertFalse(dusk.wanted("example.com"))
        XCTAssertNil(dusk.script(for: "example.com"))
        let first = try XCTUnwrap(dusk.documentScript(for: "example.com"))
        XCTAssertTrue(first.contains("\"known\":null"))
        XCTAssertFalse(first.contains("Dark Reader v"))
        dusk.saw("example.com", dark: true)
        XCTAssertNotNil(dusk.documentScript(for: "example.com"))
        dusk.saw("example.com", dark: false)
        dusk.engine = .darkReader
        let next = try XCTUnwrap(dusk.documentScript(for: "example.com"))
        XCTAssertTrue(next.contains("Dark Reader v"))
        XCTAssertTrue(next.contains("\"known\":null"), "Each new document can have a different native theme.")
        XCTAssertNotNil(dusk.script(for: "example.com", light: true), "seen light just now")
        dusk.choose(false, for: "example.com", native: false)
        XCTAssertNil(dusk.documentScript(for: "example.com"))
        XCTAssertNil(dusk.documentScript(for: nil))
        dusk.dark = false
        XCTAssertNil(dusk.documentScript(for: "another.example"))
        dusk.dark = true
        dusk.on = false
        XCTAssertNil(dusk.documentScript(for: "another.example"))
    }

    func testDarkCoverIncludesRailEndsOnStopAndCannotSurviveANewDocument() {
        let tab = Tab()
        defer { tab.close() }
        tab.beginDuskWait(true)
        XCTAssertTrue(tab.duskPending)
        XCTAssertEqual(tab.behindClock, Dusk.underPage)
        XCTAssertEqual(tab.railColour, Dusk.underPage)
        tab.dusked = true
        tab.endDuskWait()
        XCTAssertFalse(tab.duskPending)
        XCTAssertEqual(tab.railColour, Dusk.underPage)
        tab.beginDuskWait(true)
        tab.stop()
        XCTAssertFalse(tab.duskPending)
        tab.beginDuskWait(true)
        tab.beginDuskWait(false)
        XCTAssertFalse(tab.dusked)
        XCTAssertFalse(tab.duskPending)
    }

    func testALightSiteIsDarkenedFromItsNextPageAndADarkOneNever() {
        let dusk = dusk()
        dusk.saw("example.com", dark: false)
        dusk.saw("en.wikipedia.org", dark: true)
        XCTAssertTrue(dusk.wanted("example.com"))
        XCTAssertFalse(dusk.unsure("example.com"))
        XCTAssertFalse(dusk.wanted("en.wikipedia.org"))
        XCTAssertTrue(dusk.unsure("en.wikipedia.org"), "known dark: each page only looked at, from outside")
        XCTAssertNil(dusk.script(for: "en.wikipedia.org"))
        XCTAssertEqual(dusk.update(for: "en.wikipedia.org"), Dusk.letGo)
    }

    func testWhatWasMeasuredIsNeverWrittenDown() {
        dusk().saw("example.com", dark: false)
        XCTAssertTrue(dusk().unsure("example.com"), "a new session knows nothing")
        XCTAssertNil(store.dictionary(forKey: "dusk.sites"))
    }

    func testAChoiceAgainstTheMeasuringIsKept() {
        let dusk = dusk()
        dusk.choose(false, for: "example.com", native: false)
        XCTAssertEqual(store.dictionary(forKey: "dusk.sites") as? [String: Bool], ["example.com": false])
        XCTAssertFalse(dusk.wanted("example.com"))
        XCTAssertFalse(dusk.unsure("example.com"), "switched by hand: not looked at")
        XCTAssertNil(dusk.script(for: "example.com", light: true), "left alone, even when seen light")

        dusk.choose(true, for: "en.wikipedia.org", native: true)
        XCTAssertTrue(dusk.wanted("en.wikipedia.org"))
        XCTAssertEqual(Dusk(store: store).sites, ["example.com": false, "en.wikipedia.org": true])
    }

    func testAChoiceThatAgreesWithTheMeasuringGoes() {
        let dusk = dusk()
        dusk.choose(false, for: "example.com", native: false)
        dusk.choose(true, for: "example.com", native: false)
        XCTAssertEqual(dusk.sites, [:])
        dusk.choose(false, for: "en.wikipedia.org", native: true)
        XCTAssertEqual(dusk.sites, [:])
        // Not measured yet is taken for light, which is what gets darkened.
        dusk.choose(true, for: "news.ycombinator.com", native: nil)
        XCTAssertEqual(dusk.sites, [:])
        dusk.choose(false, for: "news.ycombinator.com", native: nil)
        XCTAssertEqual(dusk.sites, ["news.ycombinator.com": false])
    }

    func testEveryChangeIsPassedOn() {
        let dusk = Dusk(store: store)
        let start = dusk.revision
        dusk.on = true
        dusk.on = true
        XCTAssertEqual(dusk.revision, start + 1, "only a change")
        dusk.choose(true, for: "example.com", native: true)
        XCTAssertEqual(dusk.revision, start + 2)
    }

    func testThePageIsToldOnlyAboutItsOwnSite() throws {
        let dusk = dusk()
        dusk.saw("example.com", dark: false)
        dusk.choose(false, for: "other.example", native: false)
        let script = try XCTUnwrap(dusk.script(for: "example.com"))
        XCTAssertTrue(script.contains("\"host\":\"example.com\""))
        XCTAssertTrue(script.contains("\"known\":false"))
        XCTAssertFalse(script.contains("other.example"))
        XCTAssertFalse(script.contains("/*COLOURS*/"), "the colour engine is in its place")
        XCTAssertFalse(script.contains("office"), "the Mac's names are Lun's here")
    }

    func testThePrivateSwitchIsForThisPageAlone() {
        let dusk = dusk()
        XCTAssertTrue(dusk.forced(for: "example.com", true).contains("\"choice\":true"))
        XCTAssertEqual(dusk.forced(for: "example.com", false), "window.__lunDusk && window.__lunDusk.force(false)")
        XCTAssertEqual(dusk.sites, [:])
    }

    func testTheFilterIsKeptOffGooglesEditors() {
        XCTAssertFalse(Dusk.filters("docs.google.com"))
        XCTAssertTrue(Dusk.filters("example.com"))
    }

    // MARK: - a picture of the page

    private func pixels(_ list: [(UInt8, UInt8, UInt8, UInt8)]) -> [UInt8] {
        list.flatMap { [$0.0, $0.1, $0.2, $0.3] }
    }

    func testAWhitePageIsLightAndABlackOneDark() {
        XCTAssertEqual(Dusk.dark(pixels(Array(repeating: (255, 255, 255, 255), count: 16))), false)
        XCTAssertEqual(Dusk.dark(pixels(Array(repeating: (0, 0, 0, 255), count: 16))), true)
        XCTAssertEqual(Dusk.dark(pixels(Array(repeating: (24, 24, 27, 255), count: 16))), true, "a dark grey")
    }

    func testMostOfThePageDecides() {
        let mostlyWhite = Array(repeating: (UInt8(255), UInt8(255), UInt8(255), UInt8(255)), count: 10)
            + Array(repeating: (UInt8(0), UInt8(0), UInt8(0), UInt8(255)), count: 6)
        XCTAssertEqual(Dusk.dark(pixels(mostlyWhite)), false)
        let mostlyBlack = Array(repeating: (UInt8(255), UInt8(255), UInt8(255), UInt8(255)), count: 6)
            + Array(repeating: (UInt8(0), UInt8(0), UInt8(0), UInt8(255)), count: 10)
        XCTAssertEqual(Dusk.dark(pixels(mostlyBlack)), true)
    }

    func testAMidGreyIsDarkByItsLuminanceNotItsNumber() {
        // #999 is 153 of 255, but only about 0.32 of white's light.
        XCTAssertEqual(Dusk.dark(pixels(Array(repeating: (153, 153, 153, 255), count: 4))), true)
        XCTAssertEqual(Dusk.dark(pixels(Array(repeating: (170, 170, 170, 255), count: 4))), false)
    }

    func testAPageNotDrawnYetHasNoAnswer() {
        XCTAssertNil(Dusk.dark(pixels(Array(repeating: (0, 0, 0, 0), count: 16))), "see-through, not black")
        let partly = Array(repeating: (UInt8(0), UInt8(0), UInt8(0), UInt8(0)), count: 10)
            + Array(repeating: (UInt8(255), UInt8(255), UInt8(255), UInt8(255)), count: 6)
        XCTAssertNil(Dusk.dark(pixels(partly)))
        XCTAssertNil(Dusk.dark([]))
    }

    func testOnlyWhatIsThereCounts() {
        // Half see-through, half white: white, not dark for the nothing.
        let half = Array(repeating: (UInt8(0), UInt8(0), UInt8(0), UInt8(0)), count: 8)
            + Array(repeating: (UInt8(255), UInt8(255), UInt8(255), UInt8(255)), count: 8)
        XCTAssertEqual(Dusk.dark(pixels(half)), false)
        // Premultiplied: white at half alpha is 128s, and still white.
        XCTAssertEqual(Dusk.dark(pixels(Array(repeating: (200, 200, 200, 200), count: 4))), false)
    }
}
