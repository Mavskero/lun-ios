import Foundation

// Where this browser keeps what it knows. Its own container, its own settings —
// nothing here reaches for anything on a Mac, and nothing on a Mac reaches for
// anything here.
enum Store {
    static let folder: URL = {
        // Bookmarks and the session can be written before the first
        // favicon or snapshot creates its own subdirectory.
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    static func file(_ name: String) -> URL {
        folder.appendingPathComponent(name)
    }

    static let settings = UserDefaults.standard
}
