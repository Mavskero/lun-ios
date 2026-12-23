import XCTest
@testable import Lun

/// New tab, tapped or held, and the browser it says it is.
@MainActor
final class NewTabTests: XCTestCase {
    func testAPrivateTabBringsThePrivateTabsWithIt() {
        let browser = Browser()
        browser.newTab(private: true)
        XCTAssertEqual(browser.active?.isPrivate, true)
        XCTAssertTrue(browser.privateView)
        XCTAssertTrue(browser.editing)

        // Looking at the ordinary tabs with that empty private one in front:
        // the same tab, and the private tabs again.
        let count = browser.tabs.count
        browser.privateView = false
        browser.newTab(private: true)
        XCTAssertEqual(browser.tabs.count, count)
        XCTAssertTrue(browser.privateView)

        browser.newTab()
        XCTAssertEqual(browser.active?.isPrivate, false)
        XCTAssertFalse(browser.privateView)
    }

    /// The field may be up with its keyboard put away: New tab asks again.
    func testNewTabAsksForTheCaretEvenOnAnEmptyTab() {
        let browser = Browser()
        browser.newTab()
        let asked = browser.caretAsked
        browser.newTab()
        XCTAssertGreaterThan(browser.caretAsked, asked)
    }

    /// A finger that slides a little on the address still means a tap; one
    /// that goes on, or rests, is dragging the bar.
    func testATapOnTheAddressMaySlip() {
        XCTAssertTrue(Slip.mayBeTap(moved: CGPoint(x: 12, y: 0), held: 0.1))
        XCTAssertTrue(Slip.mayBeTap(moved: CGPoint(x: -8, y: -16), held: 0.2))
        XCTAssertFalse(Slip.mayBeTap(moved: CGPoint(x: 21, y: 0), held: 0.1))
        XCTAssertFalse(Slip.mayBeTap(moved: CGPoint(x: 0, y: -40), held: 0.1))
        XCTAssertFalse(Slip.mayBeTap(moved: CGPoint(x: 12, y: 0), held: 0.5))
        XCTAssertFalse(Slip.mayBeTap(moved: CGPoint(x: 12, y: 0), held: nil))
    }

    /// Sites turn phones away by the word "Mobile" (Huawei's developer
    /// console): the computer's version must not say it.
    func testTheDesktopVersionDoesNotSayItIsAPhone() {
        XCTAssertTrue(Web.userAgentTail.contains("Mobile/"))
        XCTAssertNil(Web.desktopUserAgent.range(of: "Mobile|iPhone|iPad", options: .regularExpression))
        XCTAssertTrue(Web.desktopUserAgent.contains("Macintosh"))
        XCTAssertTrue(Web.desktopUserAgent.hasSuffix("Safari/605.1.15"))
    }
}
