import PhotosUI
import SwiftUI

struct HomeBackgroundRow: View {
    @ObservedObject private var wallpaper = HomeWallpaper.shared

    var body: some View {
        NavigationLink {
            HomeBackgroundSettings()
        } label: {
            HStack(spacing: 10) {
                Text("Start Page Background")
                Spacer()
                Text(wallpaper.image == nil ? LocalizedStringKey("Follow Theme") : "Custom Image")
                    .foregroundStyle(.secondary)
                HomeBackground()
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.hairline, lineWidth: 0.5))
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct HomeBackgroundSettings: View {
    @ObservedObject private var wallpaper = HomeWallpaper.shared
    @State private var selection: PhotosPickerItem?
    @State private var pickingFile = false
    @State private var importing = false
    @State private var failed = false
    @GestureState private var dragged: UnitPoint?

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    preview(wide: false)
                        .aspectRatio(466.0 / 678, contentMode: .fit)
                    preview(wide: true)
                        .aspectRatio(951.0 / 669, contentMode: .fit)
                }
                .frame(maxWidth: 400)
                .frame(height: 174)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            } footer: {
                if wallpaper.image != nil {
                    Text("Drag either preview to adjust the crop. Changes are saved automatically.")
                } else {
                    Text("The start page follows your theme until you choose a picture.")
                }
            }

            Section {
                PhotosPicker(selection: $selection, matching: .images) {
                    Label("Choose from Photos", systemImage: "photo.on.rectangle")
                }
                Button {
                    pickingFile = true
                } label: {
                    Label("Choose from Files", systemImage: "folder")
                }
                if importing {
                    HStack {
                        ProgressView()
                        Text("Preparing image…").foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Lun saves a copy on this device. Your original stays unchanged.")
            }
            .disabled(importing)

            if wallpaper.image != nil {
                Section {
                    VStack(spacing: 6) {
                        HStack {
                            Text("Fade Image")
                            Spacer()
                            Text(wallpaper.fade, format: .percent.precision(.fractionLength(0)))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $wallpaper.fade, in: 0...0.8, step: 0.01)
                            .accessibilityLabel("Fade Image")
                    }
                    Toggle("Blur Background", isOn: $wallpaper.blurred).tint(.green)
                    Button("Center Image") { wallpaper.position(.center) }
                        .disabled(wallpaper.alignment == .center)
                }
                .disabled(importing)
                Section {
                    Button("Restore Theme Background") {
                        do { try wallpaper.restoreTheme() }
                        catch { failed = true }
                    }
                }
                .disabled(importing)
            }
        }
        .navigationTitle("Start Page Background")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: selection) { _, item in
            guard let item else { return }
            load {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return data
            }
        }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.image]) { result in
            load {
                let url = try result.get()
                return try await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try Data(contentsOf: url)
                }.value
            }
        }
        .alert("Couldn't update the background", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The previous background is still in use. Try again or choose another image.")
        }
    }

    private func load(_ data: @escaping () async throws -> Data) {
        importing = true
        Task {
            defer { importing = false; selection = nil }
            do {
                try await wallpaper.replace(with: data())
                Feel.tick()
            } catch is CancellationError {
            } catch {
                failed = true
            }
        }
    }

    private func preview(wide: Bool) -> some View {
        let edge = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return GeometryReader { screen in
            // On an open Duo the single-tab toolbar occupies the top 92 pt.
            // The picture and the drag gesture share the remaining viewport.
            VStack(spacing: 0) {
                if wide {
                    controls(wide: true)
                        .frame(height: screen.size.height * 92 / 669)
                        .background(Palette.backdrop)
                }
                HomeBackground(previewPosition: dragged)
                    .overlay(alignment: .bottom) {
                        if !wide { controls(wide: false).padding(.bottom, 7) }
                    }
                    .overlay { placementGesture }
            }
        }
        .clipShape(edge)
        .overlay(edge.strokeBorder(Palette.hairline, lineWidth: 0.5))
        .accessibilityHidden(true)
    }

    private func controls(wide: Bool) -> some View {
        let glass = Palette.ground.opacity(0.78)
        return HStack(spacing: 5) {
            if wide { Circle().fill(glass).frame(width: 12) }
            Capsule().fill(glass)
                .overlay(Capsule().fill(Palette.ink.opacity(0.36)).frame(width: 22, height: 2))
            Circle().fill(glass).frame(width: 12)
        }
        .frame(height: 12)
        .padding(.horizontal, 7)
    }

    @ViewBuilder private var placementGesture: some View {
        if let image = wallpaper.image, !importing {
            GeometryReader { geo in
                let crop = HomeCrop(image: image.size, viewport: geo.size)
                Color.clear.contentShape(Rectangle())
                    .highPriorityGesture(DragGesture(minimumDistance: 5)
                        .updating($dragged) { value, state, _ in
                            state = crop.moved(from: wallpaper.alignment, by: value.translation)
                        }
                        .onEnded { value in
                            wallpaper.position(crop.moved(from: wallpaper.alignment, by: value.translation))
                        })
            }
        }
    }
}
