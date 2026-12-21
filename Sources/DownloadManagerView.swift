import QuickLook
import SwiftUI
import UIKit

/// Native downloads manager: live `WKDownload` transfers at the top (progress
/// and per-item cancel), recent failures clearly surfaced, and persisted files
/// from `Documents/Downloads` below (preview, share, save to Files, and delete
/// with confirmation).
struct DownloadManagerView: View {
    @ObservedObject var downloads: Downloads
    /// False (default) wraps in a `NavigationStack` with a Done button for
    /// `.sheet` presentation; true lets callers push it inside an existing stack.
    var embedded: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var previewURL: URL?
    @State private var pendingDelete: DownloadedFile?
    @State private var askingDeleteAll = false
    @State private var deleteTargets: [DownloadedFile] = []
    @State private var actionError: String?

    init(downloads: Downloads? = nil, embedded: Bool = false) {
        self.downloads = downloads ?? .shared
        self.embedded = embedded
    }

    private var isEmpty: Bool {
        downloads.active.isEmpty
            && downloads.failures.isEmpty
            && downloads.files.isEmpty
            && downloads.loadError == nil
    }

    private var hasManageableItems: Bool {
        !downloads.active.isEmpty || !downloads.failures.isEmpty || !downloads.files.isEmpty
    }

    private var emptyDescription: String {
        Device.pad
            ? String(localized: "Files you download appear here and in Files under On My iPad › Lun › Downloads.")
            : String(localized: "Files you download appear here and in Files under On My iPhone › Lun › Downloads.")
    }

    private var storageFooter: String {
        Device.pad
            ? String(localized: "Saved in Files under On My iPad › Lun › Downloads.")
            : String(localized: "Saved in Files under On My iPhone › Lun › Downloads.")
    }

    private var deleteFileMessage: String {
        Device.pad
            ? String(localized: "This removes the file from Lun's Downloads folder on this iPad.")
            : String(localized: "This removes the file from Lun's Downloads folder on this iPhone.")
    }

    private var deleteAllTitle: String {
        let count = deleteTargets.count
        return count == 1
            ? String(localized: "Delete 1 downloaded file?")
            : String(localized: "Delete \(count) downloaded files?")
    }

    private var deleteAllMessage: String {
        Device.pad
            ? String(localized: "This removes every downloaded file from this iPad. Downloads in progress keep going.")
            : String(localized: "This removes every downloaded file from this iPhone. Downloads in progress keep going.")
    }

    private var deleteFileBinding: Binding<Bool> {
        Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )
    }

    private var actionErrorBinding: Binding<Bool> {
        Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )
    }

    var body: some View {
        if embedded {
            content
        } else {
            NavigationStack {
                content
            }
            .tint(Palette.ink)
        }
    }

    private var content: some View {
        List {
            if let loadError = downloads.loadError {
                loadErrorSection(loadError)
            }

            if !downloads.active.isEmpty {
                Section {
                    ForEach(downloads.active) { item in
                        ActiveDownloadRow(
                            item: item,
                            accessibilityLayout: dynamicTypeSize.isAccessibilitySize
                        ) {
                            downloads.cancel(item.id)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                downloads.cancel(item.id)
                            } label: {
                                Label("Cancel Download", systemImage: "xmark")
                            }
                        }
                        .contextMenu {
                            if let sourceURL = item.sourceURL {
                                Button {
                                    UIPasteboard.general.url = sourceURL
                                    Feel.tick()
                                } label: {
                                    Label("Copy Link", systemImage: "link")
                                }
                            }
                            Button(role: .destructive) {
                                downloads.cancel(item.id)
                            } label: {
                                Label("Cancel Download", systemImage: "xmark")
                            }
                        }
                    }
                } header: {
                    Text("In Progress")
                }
            }

            if !downloads.failures.isEmpty {
                Section {
                    ForEach(downloads.failures) { failure in
                        FailedDownloadRow(
                            failure: failure,
                            accessibilityLayout: dynamicTypeSize.isAccessibilitySize
                        ) {
                            Feel.tick()
                            downloads.dismissFailure(failure.id)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button {
                                Feel.tick()
                                downloads.dismissFailure(failure.id)
                            } label: {
                                Label("Dismiss", systemImage: "xmark")
                            }
                            .tint(.secondary)
                        }
                        .contextMenu {
                            if let sourceURL = failure.sourceURL {
                                Button {
                                    UIPasteboard.general.url = sourceURL
                                    Feel.tick()
                                } label: {
                                    Label("Copy Link", systemImage: "link")
                                }
                            }
                            Button {
                                Feel.tick()
                                downloads.dismissFailure(failure.id)
                            } label: {
                                Label("Dismiss", systemImage: "xmark")
                            }
                        }
                    }
                } header: {
                    Text("Failed")
                }
            }

            if !downloads.files.isEmpty {
                Section {
                    ForEach(downloads.files) { file in
                        DownloadedFileRow(
                            file: file,
                            accessibilityLayout: dynamicTypeSize.isAccessibilitySize,
                            onPreview: { preview(file) },
                            onShare: { share(file) },
                            onExport: { export(file) },
                            onRequestDelete: { pendingDelete = file }
                        )
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingDelete = file
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            Button {
                                share(file)
                            } label: {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .tint(Palette.muted)
                        }
                        .contextMenu {
                            Button {
                                preview(file)
                            } label: {
                                Label("Preview", systemImage: "eye")
                            }
                            Button {
                                share(file)
                            } label: {
                                Label("Share…", systemImage: "square.and.arrow.up")
                            }
                            Button {
                                export(file)
                            } label: {
                                Label("Save to Files", systemImage: "folder")
                            }
                            Divider()
                            Button(role: .destructive) {
                                pendingDelete = file
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    Text("Downloaded")
                } footer: {
                    Text(storageFooter)
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if isEmpty {
                ContentUnavailableView {
                    Label("No Downloads", systemImage: "arrow.down.circle")
                        .foregroundStyle(Palette.ink)
                } description: {
                    Text(emptyDescription)
                        .foregroundStyle(Palette.muted)
                }
            }
        }
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if hasManageableItems {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        if !downloads.active.isEmpty {
                            Button(role: .destructive) {
                                downloads.cancel()
                            } label: {
                                Label("Cancel All Downloads", systemImage: "xmark.circle")
                            }
                        }
                        if !downloads.failures.isEmpty {
                            Button {
                                Feel.tick()
                                downloads.clearFailures()
                            } label: {
                                Label("Clear Failed", systemImage: "checkmark.circle")
                            }
                        }
                        if !downloads.files.isEmpty {
                            if !downloads.active.isEmpty || !downloads.failures.isEmpty {
                                Divider()
                            }
                            Button(role: .destructive) {
                                deleteTargets = downloads.files
                                askingDeleteAll = true
                            } label: {
                                Label("Delete All…", systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("More")
                }
            }

            if !embedded {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .refreshable {
            downloads.reloadFiles()
        }
        .onAppear {
            downloads.reloadFiles()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                downloads.reloadFiles()
            }
        }
        .onChange(of: previewURL) { oldValue, newValue in
            // Refresh size/date if the user edited the file with QuickLook Markup.
            if oldValue != nil, newValue == nil {
                downloads.reloadFiles()
            }
        }
        .animation(reduceMotion ? Motion.quick : Motion.settle, value: downloads.active.map(\.id))
        .animation(reduceMotion ? Motion.quick : Motion.settle, value: downloads.failures.map(\.id))
        .animation(reduceMotion ? Motion.quick : Motion.settle, value: downloads.files.map(\.id))
        .quickLookPreview($previewURL)
        .confirmationDialog(
            pendingDelete.map { String(localized: "Delete “\($0.name)”?") } ?? "",
            isPresented: deleteFileBinding,
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { file in
            Button("Delete", role: .destructive) {
                confirmDelete(file)
            }
        } message: { _ in
            Text(deleteFileMessage)
        }
        .confirmationDialog(
            deleteAllTitle,
            isPresented: $askingDeleteAll,
            titleVisibility: .visible
        ) {
            Button("Delete All", role: .destructive) {
                confirmDeleteAll()
            }
        } message: {
            Text(deleteAllMessage)
        }
        .alert(
            String(localized: "Couldn't complete action"),
            isPresented: actionErrorBinding
        ) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    @ViewBuilder
    private func loadErrorSection(_ message: String) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.scaled(16, weight: .medium))
                        .foregroundStyle(.red)
                        .accessibilityHidden(true)
                    Text("Couldn't load downloads")
                        .font(.scaled(15, weight: .medium))
                        .foregroundStyle(Palette.ink)
                }
                Text(message)
                    .font(.scaled(13))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try Again") {
                    Feel.tick()
                    downloads.reloadFiles()
                }
                .buttonStyle(.borderless)
                .font(.scaled(14, weight: .medium))
                .foregroundStyle(Palette.ink)
                .padding(.top, 2)
            }
            .padding(.vertical, 4)
        }
    }

    private func preview(_ file: DownloadedFile) {
        guard downloads.fileExists(file) else {
            missingFile()
            return
        }
        Feel.tick()
        previewURL = file.url
    }

    private func share(_ file: DownloadedFile) {
        guard downloads.fileExists(file) else {
            missingFile()
            return
        }
        Feel.tick()
        Present.share([file.url])
    }

    private func export(_ file: DownloadedFile) {
        guard downloads.fileExists(file) else {
            missingFile()
            return
        }
        Feel.tick()
        Present.export(file.url)
    }

    private func missingFile() {
        Feel.refuse()
        downloads.reloadFiles()
        actionError = String(localized: "This file is no longer in Downloads.")
    }

    private func confirmDelete(_ file: DownloadedFile) {
        pendingDelete = nil
        if let current = previewURL, Downloads.canonicalPath(current) == file.id {
            previewURL = nil
        }
        do {
            try downloads.delete([file])
            Feel.tick()
        } catch {
            Feel.refuse()
            actionError = String(localized: "Couldn't delete “\(file.name)”: \(error.localizedDescription)")
        }
    }

    private func confirmDeleteAll() {
        askingDeleteAll = false
        previewURL = nil
        do {
            try downloads.delete(deleteTargets)
            Feel.tick()
        } catch {
            Feel.refuse()
            actionError = String(localized: "Couldn't delete some files: \(error.localizedDescription)")
        }
    }
}

// MARK: - Rows

private struct FileIconWell: View {
    let symbol: String
    var destructive = false

    var body: some View {
        Image(systemName: symbol)
            .font(.scaled(16, weight: .medium))
            .foregroundStyle(destructive ? Color.red : Palette.ink)
            .frame(width: 36, height: 36)
            .background(
                destructive ? Color.red.opacity(0.11) : Palette.wash,
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(destructive ? Color.red.opacity(0.22) : Palette.hairline, lineWidth: 1)
            )
            .accessibilityHidden(true)
    }
}

private struct ActiveDownloadRow: View {
    let item: ActiveDownload
    let accessibilityLayout: Bool
    let onCancel: () -> Void

    var body: some View {
        Group {
            if accessibilityLayout {
                VStack(alignment: .leading, spacing: 10) {
                    details
                    Button(role: .destructive, action: onCancel) {
                        Label("Cancel Download", systemImage: "xmark.circle")
                            .font(.scaled(14, weight: .medium))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityHint(item.filename)
                }
            } else {
                HStack(spacing: 12) {
                    FileIconWell(symbol: item.symbolName)
                    details
                    cancelButton
                }
            }
        }
        .padding(.vertical, 3)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.filename)
                .font(.scaled(15, weight: .medium))
                .foregroundStyle(Palette.ink)
                .lineLimit(accessibilityLayout ? 3 : 2)
                .truncationMode(.middle)

            if !item.isIndeterminate {
                ProgressView(value: item.clampedFraction, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(Palette.ink)
                    .accessibilityHidden(true)
            }

            HStack(spacing: 6) {
                if item.isIndeterminate {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                }
                Text(item.progressSummary)
                    .font(.scaled(12.5))
                    .foregroundStyle(Palette.muted)
                    .monospacedDigit()
                    .lineLimit(accessibilityLayout ? 2 : 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var cancelButton: some View {
        Button(action: onCancel) {
            Image(systemName: "xmark")
                .font(.scaled(12, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .frame(width: 30, height: 30)
                .background(Palette.wash, in: Circle())
                .overlay(Circle().strokeBorder(Palette.hairline, lineWidth: 1))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .contentShape(.hoverEffect, Circle())
                .hoverEffect(.highlight)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Cancel Download")
        .accessibilityHint(item.filename)
    }
}

private struct FailedDownloadRow: View {
    let failure: FailedDownload
    let accessibilityLayout: Bool
    let onDismiss: () -> Void

    var body: some View {
        Group {
            if accessibilityLayout {
                VStack(alignment: .leading, spacing: 8) {
                    details
                    Button(action: onDismiss) {
                        Label("Dismiss", systemImage: "xmark")
                            .font(.scaled(14, weight: .medium))
                            .foregroundStyle(Palette.muted)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityHint(failure.filename)
                }
            } else {
                HStack(spacing: 12) {
                    FileIconWell(symbol: "exclamationmark.circle", destructive: true)
                    details
                    dismissButton
                }
            }
        }
        .padding(.vertical, 3)
    }

    private var subtitle: String {
        let time = failure.failedAt.formatted(.relative(presentation: .named))
        if let host = failure.sourceHost {
            return "\(host) · \(time)"
        }
        return time
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(failure.filename)
                .font(.scaled(15, weight: .medium))
                .foregroundStyle(Palette.ink)
                .lineLimit(accessibilityLayout ? 3 : 2)
                .truncationMode(.middle)
            Text(failure.message)
                .font(.scaled(12.5))
                .foregroundStyle(Palette.muted)
                .lineLimit(accessibilityLayout ? 3 : 2)
                .fixedSize(horizontal: false, vertical: true)
            Text(subtitle)
                .font(.scaled(11.5))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var dismissButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.scaled(12, weight: .medium))
                .foregroundStyle(Palette.muted)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .contentShape(.hoverEffect, Circle())
                .hoverEffect(.highlight)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Dismiss")
        .accessibilityHint(failure.filename)
    }
}

private struct DownloadedFileRow: View {
    let file: DownloadedFile
    let accessibilityLayout: Bool
    let onPreview: () -> Void
    let onShare: () -> Void
    let onExport: () -> Void
    let onRequestDelete: () -> Void

    var body: some View {
        Group {
            if accessibilityLayout {
                VStack(alignment: .leading, spacing: 10) {
                    previewButton
                    HStack(spacing: 16) {
                        Button(action: onShare) {
                            Label("Share", systemImage: "square.and.arrow.up")
                                .font(.scaled(14, weight: .medium))
                                .foregroundStyle(Palette.ink)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityHint(file.name)

                        moreMenu(compact: false)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    previewButton
                    HStack(spacing: 0) {
                        Button(action: onShare) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.scaled(15, weight: .medium))
                                .foregroundStyle(Palette.ink)
                                .frame(minWidth: 38, minHeight: 44)
                                .contentShape(Rectangle())
                                .contentShape(.hoverEffect, Circle())
                                .hoverEffect(.highlight)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Share")
                        .accessibilityHint(file.name)

                        moreMenu(compact: true)
                    }
                }
            }
        }
        .padding(.vertical, 3)
        .accessibilityActions {
            Button("Preview", action: onPreview)
            Button("Share…", action: onShare)
            Button("Save to Files", action: onExport)
            Button("Delete", role: .destructive, action: onRequestDelete)
        }
    }

    private var previewButton: some View {
        Button(action: onPreview) {
            HStack(spacing: 12) {
                if !accessibilityLayout {
                    FileIconWell(symbol: file.symbolName)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.name)
                        .font(.scaled(15, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(accessibilityLayout ? 3 : 2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.leading)
                    Text(file.metadataSummary)
                        .font(.scaled(12.5))
                        .foregroundStyle(Palette.muted)
                        .monospacedDigit()
                        .lineLimit(accessibilityLayout ? 2 : 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens a preview of this file.")
    }

    @ViewBuilder
    private func moreMenu(compact: Bool) -> some View {
        Menu {
            Button(action: onPreview) {
                Label("Preview", systemImage: "eye")
            }
            Button(action: onShare) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
            Button(action: onExport) {
                Label("Save to Files", systemImage: "folder")
            }
            Divider()
            Button(role: .destructive, action: onRequestDelete) {
                Label("Delete", systemImage: "trash")
            }
        } label: {
            if compact {
                Image(systemName: "ellipsis")
                    .font(.scaled(15, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .frame(minWidth: 34, minHeight: 44)
                    .contentShape(Rectangle())
                    .contentShape(.hoverEffect, Circle())
                    .hoverEffect(.highlight)
            } else {
                Label("More", systemImage: "ellipsis.circle")
                    .font(.scaled(14, weight: .medium))
                    .foregroundStyle(Palette.muted)
            }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("More")
        .accessibilityHint(file.name)
    }
}
