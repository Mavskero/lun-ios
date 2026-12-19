import SwiftUI

// An iPad window smaller than the screen wears its own close and resize
// buttons in its top leading corner, over whatever the app draws there.
// UIKit says how far they reach; SwiftUI's safe area doesn't.

/// Reports how much room the window's own buttons take from the leading
/// edge, past the safe area: 0 where there are none (a phone, a window
/// filling the screen). Laid behind the whole window, ignoring the safe area.
struct WindowControls: UIViewRepresentable {
    var room: (CGFloat) -> Void
    /// The corner's leading room however the buttons sit, up with the clock
    /// included: what a bar in the clock's row (TopBar.swift) keeps clear of.
    var corner: (CGFloat) -> Void = { _ in }

    func makeUIView(context: Context) -> Probe { Probe(room: room, corner: corner) }
    func updateUIView(_ view: Probe, context: Context) { view.room = room; view.corner = corner }

    /// The corner's leading inset less the plain one, when the window's
    /// buttons are in the content's corner. A window filling the screen
    /// keeps them up with the clock, and its corner still asks a few points
    /// for the screen's rounding: the corner's top, no lower than the safe
    /// area's, tells the two apart.
    static func room(leading: CGFloat, plain: CGFloat, top: CGFloat, plainTop: CGFloat) -> CGFloat {
        guard top - plainTop > 0.5 else { return 0 }
        return max(0, (leading - plain).rounded())
    }

    final class Probe: UIView {
        var room: (CGFloat) -> Void
        var corner: (CGFloat) -> Void
        private var last: CGFloat = -1
        private var lastCorner: CGFloat = -1

        init(room: @escaping (CGFloat) -> Void, corner: @escaping (CGFloat) -> Void) {
            self.room = room
            self.corner = corner
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            measure()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            measure()
        }

        private func measure() {
            guard #available(iOS 26, *), window != nil else { return }
            let leading = directionalEdgeInsets(for: .safeArea(cornerAdaptation: .horizontal)).leading
            let top = edgeInsets(for: .safeArea(cornerAdaptation: .vertical)).top
            let leftToRight = effectiveUserInterfaceLayoutDirection == .leftToRight
            let plain = leftToRight ? safeAreaInsets.left : safeAreaInsets.right
            let now = WindowControls.room(leading: leading, plain: plain, top: top, plainTop: safeAreaInsets.top)
            let cornerNow = max(0, (leading - plain).rounded())
            if cornerNow != lastCorner {
                lastCorner = cornerNow
                DispatchQueue.main.async { [corner] in corner(cornerNow) }
            }
            guard now != last else { return }
            last = now
            // Not in the middle of a layout pass: SwiftUI's state changes
            // after it.
            DispatchQueue.main.async { [room] in room(now) }
        }
    }
}
