import SwiftUI

/// Settings › Appearance, a page of its own: light or dark, the colour
/// behind Lun's own places, how strongly, and a gradient of one's own. The
/// two screens at the top are both the preview and the light-or-dark
/// switch, as in the iPhone's own Display settings. Every pick is worn at
/// once.
struct AppearancePage: View {
    @ObservedObject var prefs: Prefs
    @ObservedObject private var dusk = Dusk.shared
    @Environment(\.colorScheme) private var scheme
    /// Custom picked while what's worn is still a ready-made gradient: its
    /// colours match one until the first change, so the choice alone can't
    /// say Custom yet.
    @State private var customising = false

    private var custom: Bool { customising || prefs.aura.choice == .custom }

    var body: some View {
        Form {
            Section {
                ModePicker(prefs: prefs)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                Toggle(Look.system.title, isOn: Binding(
                    get: { prefs.look == .system },
                    // Off keeps what is worn now, as the iPhone's Automatic does.
                    set: { on in prefs.look = on ? .system : (scheme == .dark ? .dark : .light) }))
                    .tint(.green)
            }

            Section {
                HomeBackgroundRow()
            }

            Section("Colours") {
                tiles(AuraLook.colours.indices.map { index in index == 0 ? AuraChoice.none : .colour(index) })
            }

            Section {
                tiles([.lun] + AuraGradient.presets.indices.map(AuraChoice.preset) + [.custom])
            } header: {
                Text("Gradients")
            } footer: {
                Text("The theme applies to the tab switcher and address field. A custom start page picture takes priority.")
            }

            // With no colour there is nothing to strengthen.
            if prefs.aura.kind != .none {
                Section {
                    Picker("Strength", selection: Binding(get: { prefs.aura.strength },
                                                          set: { strength in withAnimation(Motion.settle) { prefs.aura.strength = strength } })) {
                        ForEach(AuraStrength.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Strength")
                }
            }

            if custom {
                CustomGradientSections(prefs: prefs)
            }

            Section {
                Toggle("Darken pages that stay light", isOn: $prefs.darkensPages).tint(.green)
                if prefs.darkensPages {
                    Picker("Dark mode engine", selection: $dusk.engine) {
                        Text(verbatim: "Lun").tag(Dusk.Engine.lun)
                        Text(verbatim: "Dark Reader Dynamic").tag(Dusk.Engine.darkReader)
                    }
                }
            } footer: {
                Text("While Lun is dark, pages with no dark look of their own are darkened too. Sites with one already follow it. Switch it for one site in This site.")
            }
        }
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
        .animation(Motion.settle, value: custom)
        .animation(Motion.settle, value: prefs.aura.kind == .none)
    }

    /// The choices as named tiles, four to a row.
    private func tiles(_ choices: [AuraChoice]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 14) {
            ForEach(choices.indices, id: \.self) { at in
                let choice = choices[at]
                let on = choice == .custom ? custom : !customising && prefs.aura.choice == choice
                Button {
                    Feel.tick()
                    withAnimation(Motion.settle) {
                        customising = choice == .custom
                        prefs.aura.choose(choice)
                    }
                } label: {
                    ThemeTile(name: Self.name(choice), on: on) { Self.fill(choice, look: prefs.aura) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(Self.name(choice)))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.vertical, 6)
    }

    static func name(_ choice: AuraChoice) -> String {
        switch choice {
        case .lun: return "Lun"
        case .none: return String(localized: "None")
        case .colour(let index): return AuraLook.colours[index].name
        case .preset(let at): return AuraGradient.presets[at].name
        case .custom: return String(localized: "Custom")
        }
    }

    /// A choice as its tile: the colour at full strength, so they tell
    /// apart at a glance; the screens above show it as worn.
    @ViewBuilder
    static func fill(_ choice: AuraChoice, look: AuraLook) -> some View {
        switch choice {
        case .none:
            Palette.ground.overlay(Rectangle().fill(Palette.faint).frame(width: 1.5).rotationEffect(.degrees(35)).scaleEffect(3))
        case .colour(let index):
            let rgb = AuraLook.colours[index].rgb
            Color(.sRGB, red: rgb.0, green: rgb.1, blue: rgb.2)
        case .lun:
            run(lunDot)
        case .preset(let at):
            run(dot(AuraGradient.presets[at].gradient))
        case .custom:
            if look.choice == .custom {
                run(dot(look.gradient))
            } else {
                // Not one's own yet: every hue it could be.
                AngularGradient(colors: [AuraGradient.Hue.red, .amber, .lime, .teal, .blue, .violet, .pink, .red]
                    .compactMap { OKLab(hex: AuraGradient.swatch($0))?.color }, center: .center)
            }
        }
    }

    private static func run(_ colours: [Color]) -> LinearGradient {
        LinearGradient(colors: colours, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Lun's own: what it runs through.
    static let lunDot: [Color] = [AuraGradient.Hue.amber, .pink, .violet]
        .compactMap { OKLab(hex: AuraGradient.swatch($0))?.color }

    /// A gradient as its tile: eight stops mixed as it is drawn.
    static func dot(_ gradient: AuraGradient) -> [Color] {
        let drawn = gradient.drawn
        return (0..<8).map { OKLab.along(drawn, at: Double($0) / 7).color }
    }
}

/// Settings' row for the page: the colour worn, by name and by its tile.
struct AppearanceRow: View {
    @ObservedObject var prefs: Prefs

    var body: some View {
        NavigationLink {
            AppearancePage(prefs: prefs)
        } label: {
            HStack(spacing: 10) {
                Text("Appearance")
                Spacer()
                Text(prefs.aura.name).foregroundStyle(.secondary)
                AppearancePage.fill(prefs.aura.choice, look: prefs.aura)
                    .frame(width: 22, height: 22)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Palette.hairline, lineWidth: 1))
                    .accessibilityHidden(true)
            }
        }
    }
}

/// One choice: its colour in a rounded square, a ring and a tick when worn,
/// its name under it.
private struct ThemeTile<Fill: View>: View {
    let name: String
    let on: Bool
    @ViewBuilder let fill: () -> Fill

    private static var corner: CGFloat { 12 }

    var body: some View {
        VStack(spacing: 6) {
            fill()
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Self.corner, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
                .padding(3)
                .overlay(RoundedRectangle(cornerRadius: Self.corner + 3, style: .continuous)
                    .strokeBorder(on ? Palette.ink : .clear, lineWidth: 2))
                .overlay(alignment: .topTrailing) {
                    if on {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Palette.ground, Palette.ink)
                            .offset(x: 5, y: -5)
                    }
                }
            Text(name)
                .font(.scaled(12, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Palette.ink : Palette.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .contentShape(Rectangle())
    }
}

/// Light and dark side by side, each a small screen in the colour worn:
/// tapping one wears it.
private struct ModePicker: View {
    @ObservedObject var prefs: Prefs
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 32) {
            option(.light)
            option(.dark)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    private func option(_ mode: ColorScheme) -> some View {
        // What is worn now, whether chosen or the iPhone's.
        let on = scheme == mode
        let look: Look = mode == .dark ? .dark : .light
        return Button {
            Feel.tick()
            prefs.look = look
        } label: {
            VStack(spacing: 10) {
                AuraScreen().environment(\.colorScheme, mode)
                Text(look.title)
                    .font(.scaled(14, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 21))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(on ? Palette.ground : Palette.faint, Palette.ink)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(look.title))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A gradient of one's own, under the tiles once Custom is picked: two or
/// three of the Mac's colours, the way it runs, and a grain. Every change is
/// worn at once.
private struct CustomGradientSections: View {
    @ObservedObject var prefs: Prefs
    /// The colour the swatches below the wells set.
    @State private var well = 0

    static let directions: [(angle: Int, symbol: String, name: LocalizedStringKey)] = [
        (0, "arrow.up", "Up"), (45, "arrow.up.right", "Up and right"), (90, "arrow.right", "Right"),
        (135, "arrow.down.right", "Down and right"), (180, "arrow.down", "Down"), (225, "arrow.down.left", "Down and left"),
        (270, "arrow.left", "Left"), (315, "arrow.up.left", "Up and left"),
    ]

    private var gradient: AuraGradient { prefs.aura.shownGradient }

    var body: some View {
        Section("Custom Gradient") {
            HStack(spacing: 6) {
                ForEach(gradient.colours.indices, id: \.self) { index in
                    Button {
                        well = index
                    } label: {
                        AuraDot.run([colour(gradient.colours[index])], on: well == index)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Colour \(index + 1)"))
                    .accessibilityAddTraits(well == index ? .isSelected : [])
                }
                Spacer()
                if gradient.colours.count < AuraGradient.most {
                    round("plus", "Add a Colour") {
                        edit { $0.colours.append($0.colours.last ?? AuraGradient.swatches[0].hex) }
                        well = min(gradient.colours.count - 1, AuraGradient.most - 1)
                    }
                } else {
                    round("minus", "Remove the Last Colour") {
                        edit { $0.colours.removeLast() }
                        well = min(well, gradient.colours.count - 1)
                    }
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 10) {
                ForEach(AuraGradient.swatches, id: \.hex) { pick in
                    let on = gradient.colours.indices.contains(well) && gradient.colours[well] == pick.hex
                    Button {
                        Feel.tick()
                        edit { if $0.colours.indices.contains(well) { $0.colours[well] = pick.hex } }
                    } label: {
                        Circle().fill(colour(pick.hex))
                            .frame(width: AuraDot<AnyView>.size, height: AuraDot<AnyView>.size)
                            .overlay {
                                if on { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white) }
                            }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(pick.name))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)

            // An angle that is none of the eight lights none.
            Picker("Direction", selection: Binding(get: { Int(gradient.angle.rounded()) },
                                                   set: { angle in edit { $0.angle = Double(angle) } })) {
                ForEach(Self.directions, id: \.angle) { direction in
                    Image(systemName: direction.symbol)
                        .accessibilityLabel(Text(direction.name))
                        .tag(direction.angle)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }

        Section {
            Toggle("Grain", isOn: Binding(get: { gradient.grain }, set: { on in edit { $0.grain = on } }))
                .tint(.green)
        } footer: {
            Text("A faint, still grain over the colour, as on the Mac.")
        }
    }

    private func edit(_ change: (inout AuraGradient) -> Void) {
        withAnimation(Motion.settle) { prefs.aura.editGradient(change) }
    }

    private func colour(_ hex: String) -> Color { OKLab(hex: hex)?.color ?? Palette.faint }

    private func round(_ symbol: String, _ name: LocalizedStringKey, _ run: @escaping () -> Void) -> some View {
        Button {
            Feel.tick()
            run()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .frame(width: AuraDot<AnyView>.size, height: AuraDot<AnyView>.size)
                .background(Palette.wash, in: Circle())
                .padding(3)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(name))
    }
}

/// One iPhone screen in small: the tabs over the aura, as Sheet draws them.
/// Shapes only, no words, so it reads the same in every language.
private struct AuraScreen: View {
    static let height: CGFloat = 190
    private static let width = height * 0.48
    private static let corner: CGFloat = 20
    /// Glass on the aura, as near as a flat fill gets.
    private static let glass = Palette.tone(1, 0.22).opacity(0.72)

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 4) {
                Circle().fill(Self.glass).frame(width: 13, height: 13)
                Capsule().fill(Self.glass).frame(width: 28, height: 13)
                Spacer(minLength: 0)
                Circle().fill(Self.glass).frame(width: 13, height: 13)
            }
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                GridRow { card(0.55); card(0.4) }
                GridRow { card(0.35); card(0.5) }
            }
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                Circle().fill(Self.glass).frame(width: 15, height: 15)
                Capsule().fill(Self.glass).frame(height: 15)
                    .overlay(Capsule().fill(Palette.ink.opacity(0.55)).frame(width: 16, height: 2.5))
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 16)
        .padding(.bottom, 10)
        .frame(width: Self.width, height: Self.height)
        .background { Aura() }
        .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Self.corner, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
        .accessibilityHidden(true)
    }

    /// A tab: its page, then its name in muted, as long as `name` of it.
    private func card(_ name: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Palette.ground)
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 0.5))
                .aspectRatio(0.78, contentMode: .fit)
            Capsule().fill(Palette.muted.opacity(0.6))
                .frame(width: (Self.width - 22) / 2 * name, height: 2.5)
        }
    }
}
