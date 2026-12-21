import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import Lun

@MainActor
final class DownloadsTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LunDownloadsTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let folder {
            try? FileManager.default.removeItem(at: folder)
        }
        folder = nil
        try super.tearDownWithError()
    }

    // MARK: - Persistence & scanning

    func testMissingOrEmptyDirectoryProducesEmptyListWithoutError() throws {
        let missing = Downloads(directory: folder, cleanupDelay: 0)
        missing.reloadFiles()
        XCTAssertTrue(missing.files.isEmpty)
        XCTAssertNil(missing.loadError)

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        missing.reloadFiles()
        XCTAssertTrue(missing.files.isEmpty)
        XCTAssertNil(missing.loadError)
    }

    func testPersistedFilesSurviveRelaunchAndSortNewestFirst() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let older = try writeFile("older.pdf", bytes: 120, modifiedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let newer = try writeFile("newer.png", bytes: 2_048, modifiedAt: Date(timeIntervalSince1970: 1_700_003_600))
        let middle = try writeFile("middle.txt", bytes: 42, modifiedAt: Date(timeIntervalSince1970: 1_700_001_800))
        _ = try writeFile(".hidden", bytes: 10, modifiedAt: Date(timeIntervalSince1970: 1_700_009_000))
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("Subfolder", isDirectory: true),
            withIntermediateDirectories: true
        )

        // Fresh instance simulates closing and reopening Lun.
        let downloads = Downloads(directory: folder, cleanupDelay: 0)
        downloads.reloadFiles()
        XCTAssertNil(downloads.loadError)
        XCTAssertEqual(downloads.files.map(\.name), [newer.lastPathComponent, middle.lastPathComponent, older.lastPathComponent])
        XCTAssertEqual(downloads.files.map(\.size), [2_048, 42, 120])
        XCTAssertEqual(downloads.files[0].symbolName, "photo")
        XCTAssertEqual(downloads.files[2].symbolName, "doc.richtext")
    }

    // MARK: - Filenames & collisions

    func testFilenameSanitizationAndCollisionResolution() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        XCTAssertEqual(Downloads.sanitizedFilename("  "), String(localized: "Download"))
        XCTAssertEqual(Downloads.sanitizedFilename("../nested/report.pdf"), "report.pdf")
        XCTAssertEqual(Downloads.sanitizedFilename("..secret.txt"), "secret.txt")
        XCTAssertEqual(Downloads.sanitizedFilename("a:b.pdf"), "a-b.pdf")

        _ = try writeFile("report.pdf", bytes: 10, modifiedAt: Date())
        let second = Downloads.destinationURL(in: folder, suggestedFilename: "report.pdf")
        XCTAssertEqual(second.lastPathComponent, "report 2.pdf")

        let third = Downloads.destinationURL(
            in: folder,
            suggestedFilename: "report.pdf",
            reservedPaths: [Downloads.canonicalPath(second)]
        )
        XCTAssertEqual(third.lastPathComponent, "report 3.pdf")

        _ = try writeFile("archive", bytes: 10, modifiedAt: Date())
        let secondNoExt = Downloads.destinationURL(in: folder, suggestedFilename: "archive")
        XCTAssertEqual(secondNoExt.lastPathComponent, "archive 2")
    }

    // MARK: - Live WKDownload lifecycle (via DownloadHandle)

    func testActiveDownloadExcludesPartialFileAndMovesToDownloadedOnFinish() throws {
        let downloads = Downloads(directory: folder, cleanupDelay: 0)
        let mock = MockDownload(url: URL(string: "https://example.com/files/manual.pdf"))

        let id = downloads.begin(mock)
        XCTAssertEqual(downloads.shown, .going)
        XCTAssertEqual(downloads.active.count, 1)
        XCTAssertEqual(downloads.active[0].id, id)
        XCTAssertEqual(downloads.active[0].filename, "manual.pdf")
        XCTAssertEqual(downloads.active[0].sourceHost, "example.com")

        let destination = downloads.decideDestination(for: mock, suggestedFilename: "User Manual.pdf")
        XCTAssertEqual(downloads.active[0].filename, "User Manual.pdf")

        // Simulate WebKit writing partial bytes to disk while still in progress.
        try Data(repeating: 0xAB, count: 512).write(to: destination)
        downloads.reloadFiles()
        XCTAssertTrue(downloads.files.isEmpty, "in-progress partial file must not appear in Downloaded")

        mock.downloadProgress.totalUnitCount = 1_000
        mock.downloadProgress.completedUnitCount = 400
        downloads.syncActiveProgress()
        XCTAssertEqual(downloads.active[0].completedBytes, 400)
        XCTAssertEqual(downloads.active[0].totalBytes, 1_000)
        XCTAssertEqual(downloads.active[0].clampedFraction, 0.4, accuracy: 0.001)

        downloads.complete(mock)
        XCTAssertTrue(downloads.active.isEmpty)
        XCTAssertEqual(downloads.shown, .done(folder.appendingPathComponent("User Manual.pdf")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(downloads.files.map(\.name), ["User Manual.pdf"])
        XCTAssertEqual(downloads.files.first?.size, 512)
    }

    func testCancellingOneActiveDownloadKeepsOthersAndRemovesPartialFile() async throws {
        let downloads = Downloads(directory: folder, cleanupDelay: 0)
        let first = MockDownload(url: URL(string: "https://example.com/a.zip"))
        let second = MockDownload(url: URL(string: "https://example.com/b.zip"))

        let firstID = downloads.begin(first)
        let secondID = downloads.begin(second)
        let firstDest = downloads.decideDestination(for: first, suggestedFilename: "a.zip")
        let secondDest = downloads.decideDestination(for: second, suggestedFilename: "b.zip")

        try Data(repeating: 0x01, count: 100).write(to: firstDest)
        try Data(repeating: 0x02, count: 200).write(to: secondDest)

        downloads.cancel(firstID)
        XCTAssertTrue(first.cancelled)
        XCTAssertFalse(second.cancelled)
        XCTAssertEqual(downloads.active.map(\.id), [secondID])
        XCTAssertEqual(downloads.shown, .going)

        // Allow async cleanup task to run.
        await Task.yield()
        try await Task.sleep(nanoseconds: 30_000_000)

        XCTAssertFalse(FileManager.default.fileExists(atPath: firstDest.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondDest.path))
        XCTAssertTrue(downloads.failures.isEmpty, "user cancellation should not record an error")

        downloads.cancel(secondID)
        XCTAssertTrue(downloads.active.isEmpty)
        XCTAssertNil(downloads.shown)
    }

    func testFailedDownloadRecordsFailureRemovesPartialFileAndCanBeDismissed() throws {
        let downloads = Downloads(directory: folder, cleanupDelay: 0)
        let mock = MockDownload(url: URL(string: "https://cdn.example.org/video.mp4"))
        _ = downloads.begin(mock)
        let destination = downloads.decideDestination(for: mock, suggestedFilename: "video.mp4")
        try Data(repeating: 0xFF, count: 64).write(to: destination)

        let error = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorNetworkConnectionLost,
            userInfo: [NSLocalizedDescriptionKey: "The network connection was lost."]
        )
        downloads.fail(mock, error: error)

        XCTAssertTrue(downloads.active.isEmpty)
        XCTAssertEqual(downloads.shown, .failed)
        XCTAssertEqual(downloads.failures.count, 1)
        XCTAssertEqual(downloads.failures[0].filename, "video.mp4")
        XCTAssertEqual(downloads.failures[0].message, "The network connection was lost.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertTrue(downloads.files.isEmpty)

        downloads.dismissFailure(downloads.failures[0].id)
        XCTAssertTrue(downloads.failures.isEmpty)
    }

    func testInterruptedTransfersAreNotRestoredAndConcurrentNamesAreReserved() throws {
        let downloads = Downloads(directory: folder, cleanupDelay: 0)
        let a = MockDownload(url: nil), b = MockDownload(url: nil)
        downloads.begin(a)
        downloads.begin(b)
        let first = downloads.decideDestination(for: a, suggestedFilename: "file.txt")
        let second = downloads.decideDestination(for: b, suggestedFilename: "file.txt")
        try Data("first".utf8).write(to: first)
        try Data("second".utf8).write(to: second)
        let fresh = Downloads(directory: folder)
        fresh.reloadFiles()
        XCTAssertTrue(fresh.files.isEmpty)
        downloads.complete(a)
        let confirmed = downloads.files
        downloads.complete(b)
        XCTAssertEqual(Set(downloads.files.map(\.name)), ["file.txt", "file 2.txt"])
        try downloads.delete(confirmed)
        XCTAssertEqual(downloads.files.map(\.name), ["file 2.txt"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.files.first).url), Data("second".utf8))
    }

    // MARK: - Deletion

    func testDeletingFileRemovesFromDiskAndDismissesMatchingDoneBadge() throws {
        let downloads = Downloads(directory: folder, cleanupDelay: 0)
        let mock = MockDownload(url: URL(string: "https://example.com/doc.pdf"))
        _ = downloads.begin(mock)
        let dest = downloads.decideDestination(for: mock, suggestedFilename: "doc.pdf")
        try Data(repeating: 0x33, count: 256).write(to: dest)
        downloads.complete(mock)

        let file = try XCTUnwrap(downloads.files.first)
        XCTAssertEqual(downloads.shown, .done(file.url))

        try downloads.delete([file])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))
        XCTAssertTrue(downloads.files.isEmpty)
        XCTAssertNil(downloads.shown)

        // Deleting an already-removed file succeeds cleanly without throwing.
        XCTAssertNoThrow(try downloads.delete([file]))
    }

    func testDeleteAllRemovesCompletedFilesWithoutTouchingActiveDownloads() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let saved1 = try writeFile("one.pdf", bytes: 50, modifiedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let saved2 = try writeFile("two.jpg", bytes: 80, modifiedAt: Date(timeIntervalSince1970: 1_700_000_100))

        let downloads = Downloads(directory: folder, cleanupDelay: 0)
        downloads.reloadFiles()
        XCTAssertEqual(downloads.files.count, 2)

        let activeMock = MockDownload(url: URL(string: "https://example.com/live.zip"))
        _ = downloads.begin(activeMock)
        let liveDest = downloads.decideDestination(for: activeMock, suggestedFilename: "live.zip")
        try Data(repeating: 0x77, count: 128).write(to: liveDest)

        try downloads.delete(downloads.files)
        XCTAssertTrue(downloads.files.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved1.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved2.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: liveDest.path))
        XCTAssertEqual(downloads.active.count, 1)
        downloads.cancel()
    }

    // MARK: - Formatting & Symbols

    func testSymbolMappingAndProgressFormatting() {
        XCTAssertEqual(Downloads.symbolName(forFilename: "guide.pdf"), "doc.richtext")
        XCTAssertEqual(Downloads.symbolName(forFilename: "photo.png"), "photo")
        XCTAssertEqual(Downloads.symbolName(forFilename: "clip.mp4"), "film")
        XCTAssertEqual(Downloads.symbolName(forFilename: "song.mp3"), "waveform")
        XCTAssertEqual(Downloads.symbolName(forFilename: "bundle.zip"), "doc.zipper")
        XCTAssertEqual(Downloads.symbolName(forFilename: "App.ipa"), "shippingbox")
        XCTAssertEqual(Downloads.symbolName(forFilename: "notes.txt"), "doc.text")
        XCTAssertEqual(Downloads.symbolName(forFilename: "unknown.xyz123"), "doc")

        let determinate = Downloads.progressSummary(completed: 500_000, total: 1_000_000, fraction: 0.5)
        XCTAssertTrue(determinate.contains("/"))
        XCTAssertTrue(determinate.contains("50"))

        let indeterminate = Downloads.progressSummary(completed: 0, total: -1, fraction: 0, sourceHost: "example.com")
        XCTAssertTrue(indeterminate.contains("example.com"))

        XCTAssertEqual(Downloads.combinedFraction(for: [(50, 100, 0.5), (0, -1, 0)]), 0.275, accuracy: 0.0001)
    }

    // MARK: - Helpers

    private func writeFile(_ name: String, bytes: Int, modifiedAt: Date) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(repeating: 0x41, count: bytes).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: url.path)
        return url
    }
}

@MainActor
private final class MockDownload: DownloadHandle {
    let downloadProgress = Progress()
    let downloadOriginalURL: URL?
    private(set) var cancelled = false

    init(url: URL?) {
        self.downloadOriginalURL = url
    }

    func cancelDownload(_ completion: @escaping @Sendable () -> Void) {
        cancelled = true
        completion()
    }
}
