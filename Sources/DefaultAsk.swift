import SwiftUI

// Asking once to be the default browser. iOS has no dialog an app can raise
// for it: the choice is the person's, in Settings › Apps › Default Apps. So
// Lun asks in its own words, once, and the button goes straight to that
// list. Never asked again, whatever the answer; Settings keeps the row
// (DefaultBrowserSection) for later.
//
// Only in a build that may be the default (DefaultBrowser.eligible), and
// only when iOS says Lun isn't it now: when iOS won't say (it answers a few
// times a day at most), Lun doesn't ask.

enum DefaultAsk {
    #if DEBUG
    /// `-askDefault YES`: the ask and the reminder in Settings shown
    /// whatever else holds, as for a build that isn't the default, for
    /// pictures.
    static var forced: Bool { UserDefaults.standard.bool(forKey: "askDefault") }
    #else
    static let forced = false
    #endif

    /// Whether Settings has the row at all: only in a build that may be the
    /// default.
    static var shown: Bool { DefaultBrowser.eligible || forced }

    /// Whether Lun is the default now, as iOS says: nil when it won't.
    static func status() -> Bool? { forced ? false : DefaultBrowser.isDefault() }

    /// Whether to ask now: never during the welcome, once in all.
    @MainActor
    static func due(welcoming: Bool) -> Bool {
        if forced { return true }
        guard DefaultBrowser.eligible, !DefaultBrowser.sideStoreBuild, !welcoming, !Prefs.shared.askedDefault else { return false }
        return DefaultBrowser.isDefault() == false
    }
}

struct DefaultAskView: View {
    var done: () -> Void

    /// What the sheet is cut to: just its words and its two buttons.
    static let height: CGFloat = 270

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "link")
                .font(.scaled(20, weight: .regular))
                .foregroundStyle(Palette.ink)
                .frame(width: 48, height: 48)
                .glass(Circle(), else: Palette.ground.opacity(0.6))
                .padding(.top, 26)
            Text("Open links in Lun")
                .font(.scaled(20, weight: .bold))
                .foregroundStyle(Palette.ink)
            Text("Links you tap in other apps open here. In Settings, choose Lun under Browser App.")
                .font(.scaled(15))
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 32)
            Spacer(minLength: 6)
            HStack(spacing: 10) {
                Button {
                    done()
                } label: {
                    Text("Not now")
                        .font(.scaled(16, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(Palette.ink.opacity(0.07), in: Capsule())
                }
                .buttonStyle(Squeezed())
                Button {
                    Feel.tick()
                    DefaultBrowser.openSettings()
                    done()
                } label: {
                    Text("Open Settings")
                        .font(.scaled(16, weight: .semibold))
                        .foregroundStyle(Palette.ground)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        // Lun's filled button: ink on ground, the one thing to do.
                        .background(Palette.ink, in: Capsule())
                }
                .buttonStyle(Squeezed())
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Aura().ignoresSafeArea())
    }
}
