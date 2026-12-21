import SwiftUI
import XCTest
@testable import Lun

@MainActor
final class HomeBackgroundTests: XCTestCase {
    func testBothDisplaysFillWithoutStretchingAndRetainTheOtherAxis() {
        let source = CGSize(width: 1600, height: 1200)
        let folded = HomeCrop(image: source, viewport: CGSize(width: 466, height: 678))
        XCTAssertEqual(folded.size.width, 904, accuracy: 0.001)
        XCTAssertEqual(folded.size.height, 678, accuracy: 0.001)
        let right = folded.moved(from: .center, by: CGSize(width: -900, height: 170))
        XCTAssertEqual(right, UnitPoint(x: 1, y: 0.5))

        let open = HomeCrop(image: source, viewport: CGSize(width: 951, height: 669 - 92))
        XCTAssertEqual(open.size.width, 951, accuracy: 0.001)
        XCTAssertEqual(open.size.height, 713.25, accuracy: 0.001)
        let top = open.moved(from: right, by: CGSize(width: 30, height: 300))
        XCTAssertEqual(top, UnitPoint(x: 1, y: 0))
        let middle = folded.moved(from: top, by: CGSize(width: 219, height: -30))
        XCTAssertEqual(middle.x, 0.5, accuracy: 0.0001)
        XCTAssertEqual(middle.y, 0)
    }

    func testExactFitCannotMoveOffscreen() {
        let size = CGSize(width: 383, height: 678)
        let crop = HomeCrop(image: size, viewport: size)
        XCTAssertEqual(crop.overflow, .zero)
        XCTAssertEqual(crop.moved(from: .center, by: CGSize(width: 500, height: -500)), .center)
    }

    func testImportRestartInvalidReplacementAndReset() async throws {
        let name = "HomeBackgroundTests." + UUID().uuidString
        let settings = try XCTUnwrap(UserDefaults(suiteName: name))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".jpg")
        defer {
            settings.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: file)
        }
        let first = HomeWallpaper(file: file, settings: settings)
        XCTAssertNil(first.image)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try await first.replace(with: png)
        let saved = try Data(contentsOf: file)
        XCTAssertNotEqual(saved, png)
        XCTAssertNotNil(first.image)
        first.position(UnitPoint(x: 0.2, y: 0.7))
        first.fade = 0.31
        first.blurred = true
        let next = HomeWallpaper(file: file, settings: settings)
        XCTAssertEqual(next.image?.size, CGSize(width: 1, height: 1))
        XCTAssertEqual(next.alignment, UnitPoint(x: 0.2, y: 0.7))
        XCTAssertEqual(next.fade, 0.31)
        XCTAssertTrue(next.blurred)
        do {
            try await next.replace(with: Data("not an image".utf8))
            XCTFail("An invalid photo must not replace the saved one")
        } catch {
            XCTAssertEqual(try Data(contentsOf: file), saved)
            XCTAssertEqual(next.alignment, first.alignment)
        }
        try await next.replace(with: png)
        XCTAssertEqual(next.alignment, .center)
        XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        try next.restoreTheme()
        XCTAssertNil(next.image)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let restored = HomeWallpaper(file: file, settings: settings)
        XCTAssertNil(restored.image)
        XCTAssertFalse(restored.blurred)
        XCTAssertEqual(restored.fade, 0.12)
    }
}
