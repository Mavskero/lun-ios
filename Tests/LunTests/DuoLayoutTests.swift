import SwiftUI
import WebKit
import XCTest
@testable import Lun

@MainActor
final class DuoLayoutTests: XCTestCase {
    func testOnlyADockedKeyboardReducesTheWebViewport() {
        let page = CGRect(x: 0, y: 0, width: 383, height: 678)
        func height(_ frame: CGRect) -> CGFloat { StageView.visibleHeight(in: page, keyboard: frame) }
        XCTAssertEqual(height(.null), 678)
        XCTAssertEqual(height(CGRect(x: 0, y: 678, width: 466, height: 305)), 678)
        XCTAssertEqual(height(CGRect(x: 0, y: 305, width: 466, height: 373)), 305)
        XCTAssertEqual(height(CGRect(x: 0, y: 260, width: 466, height: 418)), 260)
        XCTAssertEqual(height(CGRect(x: 100, y: 200, width: 200, height: 180)), 678)
        XCTAssertEqual(height(CGRect(x: 130, y: 500, width: 200, height: 178)), 678)
        let inside = CGRect(x: 0, y: 0, width: 670, height: 555)
        XCTAssertEqual(StageView.visibleHeight(in: inside, keyboard: CGRect(x: -260, y: 251, width: 951, height: 304)), 251)
    }

    func testUnfoldAfterTypingDoesNotExtendPagePastWindow() {
        let stage = CGRect(x: 0, y: 0, width: 951, height: 748)
        let window = CGRect(x: 0, y: -92, width: 951, height: 669)
        let viewport = StageView.viewport(in: stage, window: window)
        XCTAssertEqual(viewport.height, 577)
        let keyboard = CGRect(x: 0, y: 245, width: 951, height: 332)
        XCTAssertEqual(StageView.visibleHeight(in: viewport, keyboard: keyboard), 245)
        let shorter = CGRect(x: 0, y: 0, width: 951, height: 555)
        XCTAssertEqual(StageView.viewport(in: shorter, window: window), shorter)
    }

    func testAddressBarInsetsCanChangeWhileTypingThenReturnOnDismiss() {
        let tab = Tab()
        defer { tab.close() }
        tab.web.frame = CGRect(x: 0, y: 0, width: 383, height: 678)
        tab.cover(top: 30, bottom: 104, least: 70, most: 104)
        tab.aboveKeyboard = true
        tab.cover(top: 30, bottom: 85, least: 70, most: 104)
        XCTAssertEqual(tab.web.scrollView.contentInset.bottom, 0)
        XCTAssertEqual(tab.web.maximumViewportInset.bottom, 0)
        tab.aboveKeyboard = false
        XCTAssertEqual(tab.web.minimumViewportInset.bottom, 70)
        XCTAssertEqual(tab.web.maximumViewportInset.bottom, 104)
        if #available(iOS 26.0, *) {
            XCTAssertEqual(tab.web.obscuredContentInsets.top, 30)
            XCTAssertEqual(tab.web.obscuredContentInsets.bottom, 85)
            XCTAssertEqual(tab.web.scrollView.contentInset.bottom, 70)
        }
    }

    func testNavigationGroupIsCentredAt618AndClearsTheBottomButtons() {
        for blank in [false, true] {
            let group = blank ? TabGroupPicker.railHeight : 2 * Metrics.pill + 10
            for height: CGFloat in [678, 720, 812] {
                let top = RailNavigation.top(height: height, bottom: 34, blank: blank)
                XCTAssertEqual(top + group / 2, height * 0.618, accuracy: 0.01)
            }
            let lowerEdge = RailNavigation.top(height: 420, bottom: 34, blank: blank) + group
            XCTAssertLessThan(lowerEdge, 420 - 34 - 2 * Metrics.pill - 22)
        }
    }

    func testFoldedPillAlwaysClearsTheRail() {
        for left in [false, true] {
            let rail = Rail(width: 83, leading: left)
            for name: CGFloat in [42, 200, 900] {
                let insets = Pill.foldedInsets(width: 466, name: name, rail: rail)
                XCTAssertEqual(insets.leading - insets.trailing, left ? 83 : -83)
                XCTAssertGreaterThanOrEqual(left ? insets.leading : insets.trailing, 99)
                XCTAssertGreaterThan(466 - insets.leading - insets.trailing, 0)
            }
        }
        let plain = Pill.foldedInsets(width: 375, name: 70, rail: Rail())
        XCTAssertEqual(plain.leading, plain.trailing)
    }

    func testToolbarReservesItsButtonsBeforeSizingTheAddress() {
        for screen: CGFloat in [700, 744, 834, 951, 1032, 1366] {
            for sidebar in [false, true] {
                let width = screen - 83 - 24 - (sidebar ? Sidebar.width : 0)
                let fit = ToolbarFit(width: width, sidebar: sidebar)
                let left: CGFloat = 84 + (fit.sidebarButton ? 50 : 0) + (fit.extras ? 50 : 0)
                let right: CGFloat = 84 + (fit.extras ? 50 : 0)
                let middle = width / 2 + fit.offset
                XCTAssertGreaterThanOrEqual(middle - fit.addressWidth / 2, left + 10)
                XCTAssertLessThanOrEqual(middle + fit.addressWidth / 2, width - right - 10)
                XCTAssertGreaterThanOrEqual(fit.addressWidth, 140)
                XCTAssertLessThanOrEqual(fit.addressWidth, 380)
            }
        }
    }

    func testZoomConvertsTheTappedCardIntoPageCoordinates() {
        let frame = CGRect(x: 264, y: 92, width: 604, height: 540)
        let card = CGRect(x: 280, y: 156, width: 195, height: 150)
        XCTAssertEqual(ContentView.localCard(card, in: frame, safe: EdgeInsets()),
                       CGRect(x: 16, y: 64, width: 195, height: 150))
        let safe = EdgeInsets(top: 50, leading: 83, bottom: 34, trailing: 0)
        XCTAssertEqual(ContentView.localCard(card, in: frame, safe: safe)?.origin, CGPoint(x: 99, y: 114))
        XCTAssertNil(ContentView.localCard(nil, in: frame, safe: safe))
    }

    func testCardExpansionStartsOnTheCardAndReachesThePageWithoutOvershoot() {
        for hz in [60, 120] {
            var last = CardExpansion.lift(at: 0)
            XCTAssertEqual(last, 1)
            for frame in 1...hz {
                let next = CardExpansion.lift(at: Double(frame) / Double(hz))
                XCTAssertLessThanOrEqual(next, last)
                XCTAssertGreaterThanOrEqual(next, 0)
                XCTAssertLessThan(last - next, 0.11)
                last = next
            }
            XCTAssertEqual(last, 0)
        }
    }

    func testTransparentWebViewDoesNotReplaceTheSavedPageColour() {
        XCTAssertEqual(Tab.pageGround(nil, previous: .white), .white)
        XCTAssertEqual(Tab.pageGround(.clear, previous: .white), .white)
        XCTAssertEqual(Tab.pageGround(.black, previous: .white), .black)
        XCTAssertEqual(Tab.pageGround(.white, previous: .black), .white)
    }

    func testTabTitlesFollowThePageEvenWhenAppAppearanceIsOpposite() {
        XCTAssertEqual(StatusBar.pageScheme(.white, scheme: .dark), .light)
        XCTAssertEqual(StatusBar.pageScheme(.black, scheme: .light), .dark)
        XCTAssertNil(StatusBar.pageScheme(.clear, scheme: .dark))
    }

    func testWakeNeverStretchesSnapshotsFromTheOtherDisplay() {
        let outside = CGSize(width: 383, height: 678)
        let inside = CGSize(width: 951, height: 555)
        XCTAssertTrue(Card.fits(CGSize(width: 1149, height: 2034), outside))
        XCTAssertFalse(Card.fits(outside, inside))
        XCTAssertFalse(Card.fits(inside, outside))
        XCTAssertFalse(Card.fits(.zero, outside))
    }

    func testRestoringWithoutASnapshotCoversPageAndRailUntilStopped() {
        let tab = Tab()
        defer { tab.close() }
        tab.restore(URL(string: "about:blank")!, title: "Restored")
        XCTAssertNil(tab.snapshot)
        tab.wake()
        XCTAssertTrue(tab.waking)
        XCTAssertEqual(tab.railColour, tab.wakeGround)
        XCTAssertEqual(tab.behindClock, tab.wakeGround)
        tab.stop()
        XCTAssertFalse(tab.waking)
    }

    func testFoldingFollowsTheFingerAndSettlesAfterOneThird() {
        let chrome = Chrome()
        chrome.follow(.by(12))
        XCTAssertEqual(chrome.fold, 12.0 / 66, accuracy: 0.0001)
        XCTAssertFalse(chrome.folded)
        chrome.follow(.by(12))
        XCTAssertTrue(chrome.folded)
        chrome.follow(.by(0))
        chrome.follow(.rest)
        XCTAssertTrue(chrome.folded)
        chrome.follow(.top)
        XCTAssertFalse(chrome.folded)
        chrome.unfold(animated: false)
        XCTAssertEqual(chrome.fold, 0)
    }
}
