import ImageIO
import SwiftUI

/// A local copy of the chosen picture. The theme used by the tab switcher
/// and the other screens stays intact when a picture is set or cleared.
@MainActor
final class HomeWallpaper: ObservableObject {
    static let shared = HomeWallpaper(file: Store.file("home-background.jpg"), settings: Store.settings)
    private static let defaultFade = 0.12

    @Published private(set) var image: UIImage?
    @Published var fade: Double { didSet { settings.set(fade, forKey: Key.fade) } }
    @Published var blurred: Bool { didSet { settings.set(blurred, forKey: Key.blur) } }
    @Published private(set) var alignment: UnitPoint

    private enum Key {
        static let fade = "home.background.fade"
        static let blur = "home.background.blur"
        static let x = "home.background.x"
        static let y = "home.background.y"
    }
    private let file: URL
    private let settings: UserDefaults

    init(file: URL, settings: UserDefaults) {
        self.file = file
        self.settings = settings
        image = UIImage(contentsOfFile: file.path)
        fade = settings.object(forKey: Key.fade) as? Double ?? Self.defaultFade
        blurred = settings.bool(forKey: Key.blur)
        alignment = UnitPoint(x: settings.object(forKey: Key.x) as? Double ?? 0.5,
                              y: settings.object(forKey: Key.y) as? Double ?? 0.5)
    }

    func position(_ point: UnitPoint) {
        alignment = point
        settings.set(Double(point.x), forKey: Key.x)
        settings.set(Double(point.y), forKey: Key.y)
    }

    /// Decode at display resolution, apply EXIF orientation, and write only
    /// the rendered pixels. Never persist the original photo or its metadata.
    func replace(with data: Data) async throws {
        let prepared = try await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceThumbnailMaxPixelSize: 2880,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary),
                  let jpeg = UIImage(cgImage: pixels).jpegData(compressionQuality: 0.91)
            else { throw CocoaError(.fileReadCorruptFile) }
            return jpeg
        }.value
        try Task.checkCancellation()
        guard let photo = UIImage(data: prepared) else { throw CocoaError(.fileReadCorruptFile) }
        try prepared.write(to: file, options: .atomic)
        // An atomic replacement creates a fresh file, so mark each copy.
        var copy = file
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try? copy.setResourceValues(resources)
        position(.center)
        image = photo
    }

    func restoreTheme() throws {
        if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
        image = nil
        position(.center)
        fade = Self.defaultFade
        blurred = false
    }
}

/// The same relative placement adapts to the available crop on either display.
struct HomeCrop {
    let size: CGSize
    let overflow: CGSize

    init(image: CGSize, viewport: CGSize) {
        let scale = max(viewport.width / max(1, image.width), viewport.height / max(1, image.height))
        size = CGSize(width: image.width * scale, height: image.height * scale)
        overflow = CGSize(width: max(0, size.width - viewport.width), height: max(0, size.height - viewport.height))
    }

    func moved(from start: UnitPoint, by drag: CGSize) -> UnitPoint {
        func fraction(_ origin: CGFloat, _ movement: CGFloat, _ room: CGFloat) -> CGFloat {
            room > 0.5 ? min(1, max(0, origin - movement / room)) : origin
        }
        return UnitPoint(x: fraction(start.x, drag.width, overflow.width),
                         y: fraction(start.y, drag.height, overflow.height))
    }
}

struct HomeBackground: View {
    @ObservedObject private var wallpaper = HomeWallpaper.shared
    var previewPosition: UnitPoint?

    var body: some View {
        if let image = wallpaper.image {
            GeometryReader { geometry in
                let crop = HomeCrop(image: image.size, viewport: geometry.size)
                let position = previewPosition ?? wallpaper.alignment
                Image(uiImage: image)
                    .resizable()
                    .frame(width: crop.size.width, height: crop.size.height)
                    .offset(x: -crop.overflow.width * position.x, y: -crop.overflow.height * position.y)
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                    .clipped()
                    .blur(radius: wallpaper.blurred ? min(geometry.size.width, geometry.size.height) * 0.026 : 0,
                          opaque: true)
                    .overlay(Palette.ground.opacity(wallpaper.fade))
                    // Keep the clock readable without a separate strip at the rail.
                    .overlay(LinearGradient(stops: [
                        .init(color: Palette.ground.opacity(0.52), location: 0),
                        .init(color: Palette.ground.opacity(0.38), location: 0.16),
                        .init(color: .clear, location: 0.34),
                        .init(color: .clear, location: 0.82),
                        .init(color: Palette.ground.opacity(0.18), location: 1)
                    ], startPoint: .top, endPoint: .bottom))
            }
            .clipped()
            .accessibilityHidden(true)
        } else {
            Aura()
        }
    }
}

/// An already visible wallpaper stays in place as the address field rises.
struct AddressBackdrop: View {
    @ObservedObject var tab: Tab
    @ObservedObject private var wallpaper = HomeWallpaper.shared

    var body: some View {
        if tab.isBlank, wallpaper.image != nil {
            Palette.ground.opacity(0.38)
        } else {
            Aura().opacity(0.82)
        }
    }
}
