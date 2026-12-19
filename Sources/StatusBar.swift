import SwiftUI
import ObjectiveC

// The clock's colour, light or dark, following what is behind it: the page's
// own colour at the top, as in Safari, rather than the app's appearance.
// SwiftUI has no say in the status bar's style, so the root controller is
// taught to answer it.

@MainActor
enum StatusBar {
    private static var style: UIStatusBarStyle = .default
    private static var taught: Set<ObjectIdentifier> = []

    /// The clock and the row of tabs both sit directly on the page's colour.
    static func pageScheme(_ colour: UIColor?, scheme: UIUserInterfaceStyle) -> ColorScheme? {
        guard let colour else { return nil }
        let resolved = colour.resolvedColor(with: UITraitCollection(userInterfaceStyle: scheme))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard resolved.getRed(&r, green: &g, blue: &b, alpha: &a), a > 0.5 else { return nil }
        return 0.2126 * r + 0.7152 * g + 0.0722 * b < 0.55 ? .dark : .light
    }

    static func follow(_ colour: UIColor?, scheme: UIUserInterfaceStyle) {
        switch pageScheme(colour, scheme: scheme) {
        case .dark: style = .lightContent
        case .light: style = .darkContent
        default: style = .default
        }
        // Applied every time, not only on a change: the first call can come
        // before the window has its root controller, and a style kept but
        // never applied left the clock dark on a dark page until the next
        // page.
        apply()
        DispatchQueue.main.async { apply() }
    }

    private static func apply() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for window in scene.windows {
                guard let root = window.rootViewController else { continue }
                teach(type(of: root))
                root.setNeedsStatusBarAppearanceUpdate()
            }
        }
    }

    /// The hosting controller's class answers preferredStatusBarStyle with
    /// ours, once.
    private static func teach(_ cls: AnyClass) {
        let id = ObjectIdentifier(cls)
        guard !taught.contains(id) else { return }
        taught.insert(id)
        let selector = #selector(getter: UIViewController.preferredStatusBarStyle)
        let block: @convention(block) (UIViewController) -> UIStatusBarStyle = { _ in
            MainActor.assumeIsolated { StatusBar.style }
        }
        let imp = imp_implementationWithBlock(block)
        let types = method_getTypeEncoding(class_getInstanceMethod(UIViewController.self, selector)!)
        if !class_addMethod(cls, selector, imp, types) {
            if let method = class_getInstanceMethod(cls, selector) { method_setImplementation(method, imp) }
        }
    }
}
