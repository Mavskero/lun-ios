import WebKit
import XCTest
@testable import Lun

// Fill Forms (Autofill.swift): a form's fields known by autocomplete and by
// their Norwegian labels, Fill offered when one has the caret, and only the
// visible, empty fields of that form filled. Sign-in and hidden fields are
// left alone.
@MainActor
final class AutofillTests: XCTestCase {
    private var savedInfo = MyInfo()
    private var savedPref = true
    private var window: UIWindow?

    override func setUp() async throws {
        savedInfo = MyInfoStore.shared.info
        savedPref = Prefs.shared.fillForms
        Prefs.shared.fillForms = true
        MyInfoStore.shared.info = MyInfo(
            givenName: "Kari", familyName: "Nordmann", email: "kari@example.com", phone: "+47 400 00 000",
            street: "Storgata 1", postalCode: "0155", city: "Oslo", country: "NO"
        )
    }

    override func tearDown() async throws {
        MyInfoStore.shared.info = savedInfo
        Prefs.shared.fillForms = savedPref
        window = nil
    }

    private static let page = """
        <!doctype html><meta name=viewport content="width=device-width">
        <form id=login><input id=user name=username><input type=password></form>
        <form id=ship>
          <input id=given autocomplete="shipping given-name">
          <input id=family autocomplete="family-name">
          <label for=mail>E-post</label><input id=mail name=x1>
          <label>Telefon <input id=tlf name=x2></label>
          <input id=street placeholder="Gateadresse">
          <input id=zip name=postnummer>
          <input id=town name=poststed value="Bergen">
          <select id=land name=land><option value="">Velg</option><option value="SE">Sverige</option><option value="NO">Norge</option></select>
          <input id=sneaky name=email2 autocomplete=email style="position:absolute;width:0;height:0;opacity:0">
        </form>
        """

    private func load() async throws -> WKWebView {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        let window = UIWindow(frame: web.frame)
        window.addSubview(web)
        window.makeKeyAndVisible()
        self.window = window
        Autofill.attend(web.configuration.userContentController)
        let loaded = expectation(description: "loaded")
        let watcher = Loaded { loaded.fulfill() }
        web.navigationDelegate = watcher
        web.loadHTMLString(Self.page, baseURL: URL(string: "https://shop.example/"))
        await fulfillment(of: [loaded], timeout: 10)
        _ = watcher
        return web
    }

    private func value(_ id: String, in web: WKWebView) async throws -> String {
        try await web.evaluateJavaScript("document.getElementById('\(id)').value") as? String ?? ""
    }

    private func waitForOffer() async throws -> Autofill.Offer {
        for _ in 0..<50 {
            if let offer = Autofill.shared.offer { return offer }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("no offer came"); throw CancellationError()
    }

    func testFillsTheFormWithTheCaret() async throws {
        let web = try await load()
        _ = try await web.evaluateJavaScript("document.getElementById('given').focus(); true")
        let offer = try await waitForOffer()
        XCTAssertEqual(offer.parts, ["Kari Nordmann", String(localized: "email"),
                                     String(localized: "phone"), String(localized: "address")])

        Autofill.shared.fill()
        try await Task.sleep(nanoseconds: 300_000_000)

        let given = try await value("given", in: web)
        let family = try await value("family", in: web)
        let mail = try await value("mail", in: web)
        let tlf = try await value("tlf", in: web)
        let street = try await value("street", in: web)
        let zip = try await value("zip", in: web)
        let town = try await value("town", in: web)
        let land = try await value("land", in: web)
        let sneaky = try await value("sneaky", in: web)
        let user = try await value("user", in: web)
        XCTAssertEqual([given, family, mail, tlf, street, zip, land],
                       ["Kari", "Nordmann", "kari@example.com", "+47 400 00 000", "Storgata 1", "0155", "NO"])
        XCTAssertEqual(town, "Bergen", "a field already filled in is kept")
        XCTAssertEqual(sneaky, "", "a field out of sight gets nothing")
        XCTAssertEqual(user, "", "another form gets nothing")
    }

    func testSignInFieldIsNotOffered() async throws {
        let web = try await load()
        _ = try await web.evaluateJavaScript("document.getElementById('given').focus(); document.getElementById('user').focus(); true")
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertNil(Autofill.shared.offer)
    }

    func testSaveAddsOnlyWhatIsMissing() {
        let have = MyInfo(givenName: "Kari", email: "kari@example.com")
        let seen = ["name": "Ola Nordmann", "email": "ola@example.com", "street": "Kirkeveien 2",
                    "postal": "0368", "city": "Oslo", "country": "NO"]
        let merged = Autofill.merge(seen, into: have)
        XCTAssertEqual(merged.givenName, "Kari", "what Your Info has is kept")
        XCTAssertEqual(merged.email, "kari@example.com")
        XCTAssertEqual(merged.street, "Kirkeveien 2")
        XCTAssertEqual(merged.country, "NO")

        let split = Autofill.merge(["name": "Anne Lise Berg"], into: MyInfo())
        XCTAssertEqual([split.givenName, split.familyName], ["Anne Lise", "Berg"])
    }

    func testCountryByCodeOrName() {
        XCTAssertEqual(Autofill.regionCode("no"), "NO")
        XCTAssertEqual(Autofill.regionCode("Norway"), "NO")
        XCTAssertEqual(Autofill.regionCode("Norge"), "NO")
        XCTAssertNil(Autofill.regionCode("Velg land"))
    }

    func testNewsletterIsNotAskedAbout() {
        XCTAssertFalse(Autofill.worthAsking(["email"]))
        XCTAssertTrue(Autofill.worthAsking(["given"]))
        XCTAssertTrue(Autofill.worthAsking(["email", "phone"]))
    }

    private static let order = """
        <!doctype html><meta name=viewport content="width=device-width">
        <form id=order onsubmit="return false">
          <input id=n autocomplete=name value="Ola Nordmann"><input id=e type=email value="ola@example.com">
          <input id=a autocomplete=street-address value="Kirkeveien 2"><button id=go>Order</button>
        </form>
        <form id=signin onsubmit="return false">
          <input type=email value="ola@example.com"><input autocomplete=name value="Ola"><input type=password value=x><button id=in>Sign in</button>
        </form>
        """

    private func sendForm(_ button: String, private isPrivate: Bool) async throws -> Autofill.Ask? {
        MyInfoStore.shared.info = MyInfo()
        Autofill.shared.notNowReset()
        let config = WKWebViewConfiguration()
        if isPrivate { config.websiteDataStore = .nonPersistent() }
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: config)
        let window = UIWindow(frame: web.frame)
        window.addSubview(web)
        window.makeKeyAndVisible()
        self.window = window
        Autofill.attend(web.configuration.userContentController)
        let loaded = expectation(description: "loaded")
        let watcher = Loaded { loaded.fulfill() }
        web.navigationDelegate = watcher
        web.loadHTMLString(Self.order, baseURL: URL(string: "https://shop.example/"))
        await fulfillment(of: [loaded], timeout: 10)
        _ = try await web.evaluateJavaScript("document.getElementById('\(button)').click(); true")
        try await Task.sleep(nanoseconds: 400_000_000)
        _ = watcher
        return Autofill.shared.ask
    }

    func testSentOrderAsksToSave() async throws {
        let ask = try await sendForm("go", private: false)
        XCTAssertEqual(ask?.info.fullName, "Ola Nordmann")
        XCTAssertEqual(ask?.info.street, "Kirkeveien 2")
        Autofill.shared.save()
        XCTAssertEqual(MyInfoStore.shared.info.email, "ola@example.com")
    }

    func testSignInIsNotAskedAbout() async throws {
        let ask = try await sendForm("in", private: false)
        XCTAssertNil(ask)
    }

    func testPrivateTabIsNotAskedAbout() async throws {
        let ask = try await sendForm("go", private: true)
        XCTAssertNil(ask)
    }

    func testNothingOfferedWithoutYourInfo() {
        XCTAssertEqual(Autofill.parts(of: MyInfo(), for: ["given", "email", "street"]), [])
        XCTAssertEqual(Autofill.parts(of: MyInfo(email: "a@b.c"), for: ["given", "email"]),
                       [String(localized: "email")])
    }
}

private final class Loaded: NSObject, WKNavigationDelegate {
    let done: () -> Void
    init(_ done: @escaping () -> Void) { self.done = done }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
}
