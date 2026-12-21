import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

// What a page hands over instead of showing: kept in the app's own Downloads
// folder (which the Files app shows, under On My iPhone › Lun › Downloads),
// offered to be saved or shared the moment it arrives, and browsable later in
// DownloadManagerView.

/// One download currently in flight, backed by a live `WKDownload`.
struct ActiveDownload: Identifiable, Equatable {
    let id: UUID
    var filename: String
    var sourceURL: URL?
    var destinationURL: URL?
    var completedBytes: Int64
    var totalBytes: Int64
    var fractionCompleted: Double

    /// WebKit does not yet know the expected size.
    var isIndeterminate: Bool { totalBytes <= 0 }

    /// Always within `0...1` and finite, safe for SwiftUI `ProgressView`.
    var clampedFraction: Double {
        guard fractionCompleted.isFinite else { return 0 }
        return min(1, max(0, fractionCompleted))
    }

    /// Hostname of the source URL, for quiet secondary context.
    var sourceHost: String? {
        guard let sourceURL else { return nil }
        let host = Address.host(sourceURL)
        return host.isEmpty ? nil : host
    }

    var symbolName: String {
        Downloads.symbolName(forFilename: filename, contentType: nil)
    }

    var progressSummary: String {
        Downloads.progressSummary(
            completed: completedBytes,
            total: totalBytes,
            fraction: clampedFraction,
            sourceHost: sourceHost
        )
    }
}

/// A download from this session that ended with an error rather than by cancel.
struct FailedDownload: Identifiable, Equatable {
    let id: UUID
    let filename: String
    let sourceURL: URL?
    let message: String
    let failedAt: Date

    var sourceHost: String? {
        guard let sourceURL else { return nil }
        let host = Address.host(sourceURL)
        return host.isEmpty ? nil : host
    }
}

/// A completed file living on disk in `Documents/Downloads`.
struct DownloadedFile: Identifiable, Equatable, Hashable {
    let url: URL
    let name: String
    let size: Int64
    let modifiedAt: Date
    let contentType: UTType?

    var id: String { Downloads.canonicalPath(url) }

    var symbolName: String {
        Downloads.symbolName(forFilename: name, contentType: contentType)
    }

    var formattedSize: String {
        Downloads.formatBytes(size)
    }

    var metadataSummary: String {
        let bytes = formattedSize
        guard modifiedAt > .distantPast else { return bytes }
        let dateText = modifiedAt.formatted(.relative(presentation: .named))
        return "\(bytes) · \(dateText)"
    }
}

/// Thin wrapper over `WKDownload` so tests can drive the real state machine
/// without constructing an opaque WebKit object.
@MainActor
protocol DownloadHandle: AnyObject {
    var downloadProgress: Progress { get }
    var downloadOriginalURL: URL? { get }
    func cancelDownload(_ completion: @escaping @Sendable () -> Void)
}

extension WKDownload: DownloadHandle {
    var downloadProgress: Progress { progress }
    var downloadOriginalURL: URL? { originalRequest?.url }
    func cancelDownload(_ completion: @escaping @Sendable () -> Void) {
        cancel { _ in completion() }
    }
}

@MainActor
final class Downloads: NSObject, ObservableObject, WKDownloadDelegate {
    static let shared = Downloads()

    /// Where completed downloads live on disk; injectable for isolated tests.
    let directory: URL
    private let fileManager: FileManager
    private let cleanupDelay: TimeInterval

    private weak var browser: Browser?
    /// WebKit writes only to temporary files. An interrupted transfer
    /// cannot appear as a completed file, even after a force quit.
    private var partials: [ObjectIdentifier: URL] = [:]

    /// The button beside the bar: there only while something downloads, and
    /// a little while after, to save or share what came.
    enum Shown: Equatable {
        case going
        case done(URL)
        case failed
    }
    @Published private(set) var shown: Shown?
    /// Active downloads currently running, newest first.
    @Published private(set) var active: [ActiveDownload] = []
    /// Recent failed downloads from this session, newest first.
    @Published private(set) var failures: [FailedDownload] = []
    /// Completed files read from `Documents/Downloads`, newest first.
    @Published private(set) var files: [DownloadedFile] = []
    /// Non-nil only when scanning an existing downloads folder fails.
    @Published private(set) var loadError: String?

    /// How far along, apart from `shown`: the ring alone redraws as it
    /// fills, never the menu under the finger.
    let part = Part()
    final class Part: ObservableObject { @Published var value: Double = 0 }

    private var going: [ObjectIdentifier: any DownloadHandle] = [:]
    private var ids: [ObjectIdentifier: UUID] = [:]
    private var keysByID: [UUID: ObjectIdentifier] = [:]
    private var watching: [ObjectIdentifier: [NSKeyValueObservation]] = [:]
    private var leave: DispatchWorkItem?
    private var progressFlush: DispatchWorkItem?
    private var lastActivePublish: CFAbsoluteTime = 0

    private static let maxFailureHistory = 20

    init(
        directory: URL = Downloads.folder,
        fileManager: FileManager = .default,
        cleanupDelay: TimeInterval = 0.5
    ) {
        self.directory = directory
        self.fileManager = fileManager
        self.cleanupDelay = cleanupDelay
        super.init()
        // The quick button is created at launch. The manager loads
        // its files on appearance so a large folder cannot delay startup.
    }

    /// Everything under way, as one fraction for the quick progress ring.
    private func progress() {
        let items = going.values.map { handle -> (completed: Int64, total: Int64, fraction: Double) in
            let p = handle.downloadProgress
            return (p.completedUnitCount, p.totalUnitCount, p.fractionCompleted)
        }
        guard !items.isEmpty else { return }
        part.value = Self.combinedFraction(for: items)
        if shown != .going { set(.going) }
    }

    private func progressChanged(for key: ObjectIdentifier) {
        guard going[key] != nil else { return }
        progress()
        scheduleActiveSync()
    }

    /// Coalesce fast KVO progress ticks so the manager list stays smooth
    /// without starving the main thread on high-speed transfers.
    private func scheduleActiveSync() {
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastActivePublish >= 0.08 {
            progressFlush?.cancel()
            progressFlush = nil
            syncActiveProgress()
            return
        }
        guard progressFlush == nil else { return }
        let delay = max(0.01, 0.08 - (now - lastActivePublish))
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.progressFlush = nil
                self.syncActiveProgress()
            }
        }
        progressFlush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func syncActiveProgress() {
        lastActivePublish = CFAbsoluteTimeGetCurrent()
        var updated = active
        var changed = false
        for index in updated.indices {
            let id = updated[index].id
            guard let key = keysByID[id], let handle = going[key] else { continue }
            let p = handle.downloadProgress
            let completed = max(0, p.completedUnitCount)
            let total = p.totalUnitCount
            let fraction = total > 0 ? min(1, max(0, p.fractionCompleted)) : 0
            if updated[index].completedBytes != completed
                || updated[index].totalBytes != total
                || abs(updated[index].fractionCompleted - fraction) >= 0.001 {
                updated[index].completedBytes = completed
                updated[index].totalBytes = total
                updated[index].fractionCompleted = fraction
                changed = true
            }
        }
        if changed { active = updated }
    }

    private func set(_ next: Shown?, for seconds: Double? = nil) {
        leave?.cancel()
        withAnimation(.spring(response: 0.36, dampingFraction: 0.8)) { shown = next }
        guard let seconds else { return }
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.spring(response: 0.36, dampingFraction: 0.9)) { self?.shown = nil }
        }
        leave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// The button tapped or its menu used: it goes.
    func dismiss() { set(nil) }

    /// Cancel a single active download and discard its partial file.
    func cancel(_ id: ActiveDownload.ID) {
        guard let key = keysByID[id], let handle = going[key] else { return }
        cleanupTracking(for: key)
        let file = partials.removeValue(forKey: key)
        schedulePartialCleanup(file, via: handle)
        Feel.tick()
        if going.isEmpty {
            part.value = 0
            set(nil)
        } else {
            progress()
        }
        reloadFiles()
    }

    /// Everything under way, stopped; what had come is thrown away.
    func cancel() {
        let current = going
        for (key, handle) in current {
            cleanupTracking(for: key)
            let file = partials.removeValue(forKey: key)
            schedulePartialCleanup(file, via: handle)
        }
        going = [:]
        ids = [:]
        keysByID = [:]
        active = []
        progressFlush?.cancel()
        progressFlush = nil
        part.value = 0
        Feel.tick()
        set(nil)
        reloadFiles()
    }

    /// Dismiss one failed download entry from the manager list.
    func dismissFailure(_ id: FailedDownload.ID) {
        failures.removeAll { $0.id == id }
    }

    /// Clear all failed download entries from this session.
    func clearFailures() {
        failures = []
    }

    /// Rescan `Documents/Downloads` so files from earlier sessions or edited in
    /// the Files app stay accurately reflected.
    func reloadFiles() {
        do {
            files = try Self.scanFiles(in: directory, fileManager: fileManager)
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    /// Whether a previously scanned file still exists on disk right now.
    func fileExists(_ file: DownloadedFile) -> Bool {
        fileManager.fileExists(atPath: file.url.path)
    }

    /// Only the files named when the user opened the confirmation.
    /// A transfer can finish while that dialog is visible.
    func delete(_ targets: [DownloadedFile]) throws {
        let known = Set(files)
        var firstError: Error?
        let donePath: String? = {
            if case .done(let current) = shown { return Self.canonicalPath(current) }
            return nil
        }()
        var removedDone = false

        for file in targets where known.contains(file) {
            do {
                let values = try file.url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
                guard values.isRegularFile == true, values.fileSize.map(Int64.init) == file.size,
                      values.contentModificationDate == file.modifiedAt else { continue }
                try fileManager.removeItem(at: file.url)
                if file.id == donePath { removedDone = true }
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                if file.id == donePath { removedDone = true }
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if removedDone { dismiss() }
        reloadFiles()
        if let firstError { throw firstError }
    }

    nonisolated static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
    }

    func take(_ download: WKDownload, from browser: Browser) {
        self.browser = browser
        download.delegate = self
        Feel.tick()
        begin(download)
    }

    /// Registers any `DownloadHandle` (live `WKDownload` or test double).
    @discardableResult
    func begin(_ handle: any DownloadHandle) -> ActiveDownload.ID {
        let key = ObjectIdentifier(handle)
        let id = UUID()
        going[key] = handle
        ids[key] = id
        keysByID[id] = key

        let progressObject = handle.downloadProgress
        let initialCompleted = max(0, progressObject.completedUnitCount)
        let initialTotal = progressObject.totalUnitCount
        let initialFraction = initialTotal > 0 ? min(1, max(0, progressObject.fractionCompleted)) : 0
        let item = ActiveDownload(
            id: id,
            filename: Self.initialFilename(from: handle.downloadOriginalURL),
            sourceURL: handle.downloadOriginalURL,
            destinationURL: nil,
            completedBytes: initialCompleted,
            totalBytes: initialTotal,
            fractionCompleted: initialFraction
        )
        active.insert(item, at: 0)

        let observations: [NSKeyValueObservation] = [
            progressObject.observe(\.fractionCompleted) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.progressChanged(for: key) }
            },
            progressObject.observe(\.completedUnitCount) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.progressChanged(for: key) }
            },
            progressObject.observe(\.totalUnitCount) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.progressChanged(for: key) }
            },
        ]
        watching[key] = observations
        if going.count == 1 {
            part.value = initialFraction
        } else {
            progress()
        }
        set(.going)
        return id
    }

    func decideDestination(
        for handle: any DownloadHandle,
        suggestedFilename: String,
        sourceURL: URL? = nil
    ) -> URL {
        let key = ObjectIdentifier(handle)
        let staging = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".part")
        let target = Self.destinationURL(
            in: directory,
            suggestedFilename: suggestedFilename,
            reservedPaths: Set(active.compactMap { $0.destinationURL.map(Self.canonicalPath) }),
            fileManager: fileManager
        )
        partials[key] = staging
        if let id = ids[key], let index = active.firstIndex(where: { $0.id == id }) {
            active[index].filename = target.lastPathComponent
            active[index].destinationURL = target
            if active[index].sourceURL == nil, let sourceURL {
                active[index].sourceURL = sourceURL
            }
        }
        syncActiveProgress()
        return staging
    }

    func complete(_ handle: any DownloadHandle) {
        let key = ObjectIdentifier(handle)
        guard let staging = partials[key], let id = ids[key],
              let proposed = active.first(where: { $0.id == id })?.destinationURL else { return }
        let file = Self.destinationURL(in: directory, suggestedFilename: proposed.lastPathComponent,
                                       fileManager: fileManager)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try fileManager.moveItem(at: staging, to: file)
        } catch {
            fail(handle, error: error)
            return
        }
        partials[key] = nil
        cleanupTracking(for: key)
        reloadFiles()
        Feel.done()
        if going.isEmpty {
            // Arrived: a tick in the button, to save or share it, for a
            // while; then it melts away. The file stays in Files › Lun.
            set(.done(file), for: 12)
        } else {
            progress()
        }
    }

    func fail(_ handle: any DownloadHandle, error: Error) {
        let key = ObjectIdentifier(handle)
        // Stopped from the button or manager: nothing to say.
        guard going[key] != nil else { return }
        let snapshot = ids[key].flatMap { id in active.first { $0.id == id } }
        cleanupTracking(for: key)
        if let partial = partials.removeValue(forKey: key) {
            try? fileManager.removeItem(at: partial)
        }
        let reason = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = FailedDownload(
            id: UUID(),
            filename: snapshot?.filename ?? Self.initialFilename(from: handle.downloadOriginalURL),
            sourceURL: snapshot?.sourceURL ?? handle.downloadOriginalURL,
            message: reason.isEmpty ? String(localized: "The download didn't finish") : reason,
            failedAt: Date()
        )
        failures.insert(entry, at: 0)
        if failures.count > Self.maxFailureHistory {
            failures = Array(failures.prefix(Self.maxFailureHistory))
        }
        Feel.refuse()
        browser?.say(String(localized: "The download didn't finish"))
        if going.isEmpty {
            part.value = 0
            set(.failed, for: 3)
        } else {
            progress()
        }
        reloadFiles()
    }

    private func cleanupTracking(for key: ObjectIdentifier) {
        going.removeValue(forKey: key)
        watching.removeValue(forKey: key)?.forEach { $0.invalidate() }
        if let id = ids.removeValue(forKey: key) {
            keysByID.removeValue(forKey: id)
            active.removeAll { $0.id == id }
        }
    }

    private func schedulePartialCleanup(_ file: URL?, via handle: any DownloadHandle) {
        let delay = cleanupDelay
        handle.cancelDownload { [weak self] in
            guard let file else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                try? (self?.fileManager ?? .default).removeItem(at: file)
            }
        }
    }

    // MARK: - WKDownloadDelegate

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String
    ) async -> URL? {
        guard going[ObjectIdentifier(download)] != nil else { return nil }
        return decideDestination(
            for: download,
            suggestedFilename: suggestedFilename,
            sourceURL: response.url
        )
    }

    func downloadDidFinish(_ download: WKDownload) {
        complete(download)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        fail(download, error: error)
    }

    // MARK: - Pure helpers

    /// Canonical filesystem path resolving `/var` vs `/private/var` symlinks.
    nonisolated static func canonicalPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Best initial display name before WebKit calls `decideDestinationUsing`.
    nonisolated static func initialFilename(from url: URL?) -> String {
        guard let url else { return String(localized: "Download") }
        let last = url.lastPathComponent
        guard !last.isEmpty, last != "/" else { return String(localized: "Download") }
        return sanitizedFilename(last)
    }

    /// Keep suggested filenames inside `Downloads` and never hidden by a leading dot.
    nonisolated static func sanitizedFilename(_ suggested: String) -> String {
        let trimmed = suggested.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return String(localized: "Download") }
        let leaf = URL(fileURLWithPath: trimmed).lastPathComponent
        var clean = leaf
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasPrefix(".") {
            clean.removeFirst()
        }
        clean = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? String(localized: "Download") : clean
    }

    /// Never over a file already there or reserved by another live download:
    /// "name 2.pdf", "name 3.pdf"…
    nonisolated static func destinationURL(
        in folder: URL,
        suggestedFilename: String,
        reservedPaths: Set<String> = [],
        fileManager: FileManager = .default
    ) -> URL {
        let name = sanitizedFilename(suggestedFilename)
        var target = folder.appendingPathComponent(name)
        let stem = target.deletingPathExtension().lastPathComponent
        let kind = target.pathExtension
        var count = 2
        while fileManager.fileExists(atPath: target.path)
                || reservedPaths.contains(canonicalPath(target)) {
            let candidate = kind.isEmpty ? "\(stem) \(count)" : "\(stem) \(count).\(kind)"
            target = folder.appendingPathComponent(candidate)
            count += 1
        }
        return target
    }

    /// Read completed files from `folder`, newest first.
    nonisolated static func scanFiles(
        in folder: URL,
        fileManager: FileManager = .default
    ) throws -> [DownloadedFile] {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: folder.path, isDirectory: &isDirectory) else {
            return []
        }
        guard isDirectory.boolValue else {
            return []
        }
        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .creationDateKey,
            .contentTypeKey,
        ]
        let urls = try fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )
        var items: [DownloadedFile] = []
        items.reserveCapacity(urls.count)
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let size = Int64(max(0, values.fileSize ?? 0))
            let modified = values.contentModificationDate ?? values.creationDate ?? .distantPast
            let type = values.contentType ?? UTType(filenameExtension: url.pathExtension)
            items.append(DownloadedFile(
                url: url,
                name: url.lastPathComponent,
                size: size,
                modifiedAt: modified,
                contentType: type
            ))
        }
        return items.sorted { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// Combined fraction for the quick progress ring beside the bar.
    nonisolated static func combinedFraction(
        for items: [(completed: Int64, total: Int64, fraction: Double)]
    ) -> Double {
        guard !items.isEmpty else { return 0 }
        let sum = items.reduce(0.0) { partial, item in
            let piece: Double
            if item.total > 0, item.fraction.isFinite {
                piece = min(1, max(0, item.fraction))
            } else {
                piece = 0.05
            }
            return partial + piece
        }
        return min(1, max(0, sum / Double(items.count)))
    }

    nonisolated static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    nonisolated static func progressSummary(
        completed: Int64,
        total: Int64,
        fraction: Double,
        sourceHost: String? = nil
    ) -> String {
        if total > 0 {
            let clamped = fraction.isFinite ? min(1, max(0, fraction)) : 0
            let percent = clamped.formatted(.percent.precision(.fractionLength(0)))
            let doneText = formatBytes(completed)
            let totalText = formatBytes(total)
            if completed <= total {
                return "\(doneText) / \(totalText) · \(percent)"
            }
            return "\(doneText) · \(percent)"
        }
        if completed > 0 {
            return "\(formatBytes(completed)) · \(String(localized: "Downloading…"))"
        }
        if let sourceHost, !sourceHost.isEmpty {
            return "\(sourceHost) · \(String(localized: "Downloading…"))"
        }
        return String(localized: "Downloading…")
    }

    /// Calm semantic SF Symbol matched to the file's type or extension.
    nonisolated static func symbolName(forFilename filename: String, contentType: UTType? = nil) -> String {
        let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
        switch ext {
        case "ipa", "apk", "dmg", "pkg", "deb", "mobileconfig":
            return "shippingbox"
        default:
            break
        }

        let type = contentType ?? (ext.isEmpty ? nil : UTType(filenameExtension: ext))

        if let type {
            if type.conforms(to: .pdf) { return "doc.richtext" }
            if type.conforms(to: .image) { return "photo" }
            if type.conforms(to: .movie) || type.conforms(to: .video) { return "film" }
            if type.conforms(to: .audio) { return "waveform" }
            if type.conforms(to: .archive) || type.conforms(to: .zip) || type.conforms(to: .gzip) {
                return "doc.zipper"
            }
            if type.conforms(to: .spreadsheet) { return "tablecells" }
            if type.conforms(to: .presentation) { return "rectangle.on.rectangle.angled" }
            if type.conforms(to: .sourceCode) || type.conforms(to: .json)
                || type.conforms(to: .xml) || type.conforms(to: .html) {
                return "chevron.left.forwardslash.chevron.right"
            }
            if type.conforms(to: .font) { return "textformat" }
            if type.conforms(to: .vCard) { return "person.crop.square" }
            if type.conforms(to: .calendarEvent) { return "calendar" }
            if type.conforms(to: .text) { return "doc.text" }
        }

        switch ext {
        case "zip", "rar", "7z", "tar", "gz", "bz2", "xz":
            return "doc.zipper"
        case "csv", "xls", "xlsx", "numbers":
            return "tablecells"
        case "ppt", "pptx", "key":
            return "rectangle.on.rectangle.angled"
        case "doc", "docx", "pages", "md", "markdown", "rtf":
            return "doc.text"
        default:
            return "doc"
        }
    }
}

/// UIKit's own sheets, from wherever SwiftUI is.
@MainActor
enum Present {
    static func share(_ items: [Any], extra: [UIActivity]? = nil) {
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: extra)
        present(sheet, popoverAnchor: true)
    }

    /// "Save to Files", for a download that has just arrived.
    static func export(_ file: URL) {
        let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        present(picker, popoverAnchor: false)
    }

    private static func present(_ controller: UIViewController, popoverAnchor: Bool, retries: Int = 3) {
        guard let host = top() else { return }
        if let dismissing = host.presentedViewController, dismissing.isBeingDismissed, retries > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                present(controller, popoverAnchor: popoverAnchor, retries: retries - 1)
            }
            return
        }
        if popoverAnchor {
            controller.popoverPresentationController?.sourceView = host.view
            controller.popoverPresentationController?.sourceRect = CGRect(
                x: host.view.bounds.midX, y: host.view.bounds.maxY - 60, width: 1, height: 1
            )
        }
        host.present(controller, animated: true)
    }

    private static func top() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.first as? UIWindowScene
        var top = scene?.keyWindow?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

/// "Save as PDF" in the share sheet: the whole page, as one PDF, to Files.
final class PDFActivity: UIActivity {
    private weak var tab: Tab?

    @MainActor init(tab: Tab) {
        self.tab = tab
        super.init()
    }

    override var activityTitle: String? { String(localized: "Save as PDF") }
    override var activityImage: UIImage? { UIImage(systemName: "doc.richtext") }
    override var activityType: UIActivity.ActivityType? { .init("com.lunbrowser.lun.pdf") }
    override class var activityCategory: UIActivity.Category { .action }

    override func canPerform(withActivityItems activityItems: [Any]) -> Bool { true }

    override func perform() {
        MainActor.assumeIsolated {
            guard let tab else {
                activityDidFinish(false)
                return
            }
            let name = (tab.title.isEmpty ? String(localized: "Page") : tab.title)
                .replacingOccurrences(of: "/", with: "-")
                .prefix(80)
            tab.web.createPDF { [weak self] result in
                guard case .success(let data) = result else {
                    self?.activityDidFinish(false)
                    return
                }
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".pdf")
                try? data.write(to: file, options: .atomic)
                self?.activityDidFinish(true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { Present.export(file) }
            }
        }
    }
}


/// The download button beside the bar, by the thumb: a ring filling while a
/// file comes, a tick once it's here (tap to save it or share it), then gone.
struct DownloadButton: View {
    @ObservedObject var downloads = Downloads.shared
    /// Optional entry point to open the full downloads manager from the quick menu.
    var openManager: (() -> Void)? = nil

    var body: some View {
        if let shown = downloads.shown {
            Menu {
                if case .done(let file) = shown {
                    Button {
                        downloads.dismiss()
                        Present.export(file)
                    } label: { Label("Save to Files", systemImage: "folder") }
                    Button {
                        downloads.dismiss()
                        Present.share([file])
                    } label: { Label("Share…", systemImage: "square.and.arrow.up") }
                    if let openManager {
                        Divider()
                        Button {
                            downloads.dismiss()
                            openManager()
                        } label: { Label("Downloads", systemImage: "arrow.down.circle") }
                    }
                } else if case .going = shown {
                    if let openManager {
                        Button { openManager() } label: {
                            Label("Downloads", systemImage: "arrow.down.circle")
                        }
                    }
                    Button(role: .destructive) { downloads.cancel() } label: {
                        Label("Stop Download", systemImage: "xmark")
                    }
                } else if case .failed = shown, let openManager {
                    Button {
                        downloads.dismiss()
                        openManager()
                    } label: { Label("Downloads", systemImage: "arrow.down.circle") }
                }
            } label: {
                ZStack {
                    switch shown {
                    case .going:
                        Filling(part: downloads.part)
                    case .done:
                        Image(systemName: "checkmark")
                            .font(.scaled(15, weight: .semibold))
                            .transition(.scale.combined(with: .opacity))
                    case .failed:
                        Image(systemName: "exclamationmark")
                            .font(.scaled(15, weight: .semibold))
                    }
                }
                .foregroundStyle(Palette.ink)
                .frame(width: 44, height: 44)
                .glass(Circle(), interactive: true, else: .clear)
                .background { if #unavailable(iOS 26.0) { Glass(shape: Circle()) } }
                .contentShape(Circle())
            }
            .accessibilityLabel("Downloads")
            .transition(.scale(scale: 0.4).combined(with: .opacity))
        }
    }
}

/// The ring, filling as the file comes.
private struct Filling: View {
    @ObservedObject var part: Downloads.Part

    var body: some View {
        ZStack {
            Circle()
                .stroke(Palette.faint.opacity(0.35), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(0.04, part.value))
                .stroke(Palette.ink, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.2), value: part.value)
            Image(systemName: "arrow.down")
                .font(.scaled(11, weight: .bold))
        }
        .frame(width: 26, height: 26)
    }
}
