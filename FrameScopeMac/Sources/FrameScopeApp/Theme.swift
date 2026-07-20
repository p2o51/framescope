//! The visual language, carried over from `src/styles.css`: calm editorial
//! dark theme, solid surfaces, hairline borders, one restrained accent, and
//! monospaced digits for every numeral.
//!
//! The web build declares `color-scheme: dark` and ships a single palette, so
//! the native window keeps the same fixed dark surfaces rather than following
//! the system appearance.

import SwiftUI

enum FS {
    static let bg = Color(hex: 0x0A0F1C)
    static let bgElev = Color(hex: 0x0D1424)
    static let surface = Color(hex: 0x111A2C)
    static let surface2 = Color(hex: 0x0F1728)
    static let inset = Color.white.opacity(0.03)

    static let border = Color.white.opacity(0.07)
    static let border2 = Color.white.opacity(0.11)

    static let text = Color(hex: 0xE8EAF2)
    static let muted = Color(hex: 0x8A92A6)
    static let faint = Color(hex: 0x565F74)

    static let accent = Color(hex: 0xC0C1FF)
    static let accent2 = Color(hex: 0x9698F0)
    static let accentInk = Color(hex: 0x0C1024)

    static let good = Color(hex: 0x5FD4A0)
    static let warn = Color(hex: 0xE2AD5C)
    static let bad = Color(hex: 0xEF7D92)

    // Chart strokes — the `.sw-*` swatches from styles.css.
    static let cAvg = Color(hex: 0xC0C1FF)
    static let cP90 = Color(hex: 0x6FB89B)
    static let cP99 = Color(hex: 0xDD8E6A)
    static let cCPU = Color(hex: 0x6FB89B)
    static let cGPU = Color(hex: 0x9B9DE0)
    static let cTemp = Color(hex: 0xD3A45E)
    static let cBar = Color(hex: 0x9B9DE0)
    static let grid = Color.white.opacity(0.05)

    static let radius: CGFloat = 16
    static let radiusSm: CGFloat = 10

    /// Stand-in for the bundled JetBrains Mono: SF Mono with tabular figures.
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}

extension View {
    /// A panel/card surface: solid fill, hairline border, generous radius.
    func fsCard(_ fill: Color = FS.surface,
                radius: CGFloat = FS.radius,
                border: Color = FS.border) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(border, lineWidth: 1)
            )
    }

    /// The uppercase tracking-wide heading above each panel.
    func fsPanelTitle() -> some View {
        font(FS.sans(11, .semibold))
            .tracking(0.9)
            .foregroundStyle(FS.muted)
            .textCase(.uppercase)
    }
}

/// A left-aligned "field label" above an input.
struct FieldLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(FS.sans(12))
            .foregroundStyle(FS.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The styled `<select>` from the web UI: leading glyph, value, chevron.
struct FSSelect<T: Hashable, Label: View>: View {
    let options: [T]
    @Binding var selection: T
    var systemImage: String
    var isEnabled: Bool = true
    @ViewBuilder var label: (T) -> Label

    var body: some View {
        Menu {
            ForEach(options, id: \.self) { opt in
                Button { selection = opt } label: { label(opt) }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 13))
                    .foregroundStyle(FS.muted)
                label(selection)
                    .font(FS.sans(13))
                    .foregroundStyle(FS.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(FS.faint)
            }
            .padding(.horizontal, 11)
            .frame(height: 38)
            .fsCard(FS.surface, radius: FS.radiusSm)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .disabled(!isEnabled || options.isEmpty)
        .opacity(isEnabled ? 1 : 0.5)
    }
}

/// The small bordered "chip" button (Connect, Foreground, …).
struct ChipButton: View {
    let title: String
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(FS.sans(12, .medium))
                .foregroundStyle(hover ? FS.accent : FS.text)
                .padding(.horizontal, 13)
                .frame(height: 38)
                .fsCard(FS.surface, radius: FS.radiusSm,
                        border: hover ? FS.accent2 : FS.border)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// The square icon button (device refresh).
struct IconButton: View {
    let systemImage: String
    let help: String
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(hover ? FS.text : FS.muted)
                .frame(width: 38, height: 38)
                .fsCard(FS.surface, radius: FS.radiusSm,
                        border: hover ? FS.border2 : FS.border)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}

/// The full-width primary action, which flips to a bordered "recording" state.
struct CTAButton: View {
    let title: String
    var recording: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(FS.sans(14, .semibold))
                .foregroundStyle(recording ? FS.bad : FS.accentInk)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(recording ? Color.clear : FS.accent,
                            in: RoundedRectangle(cornerRadius: FS.radiusSm, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: FS.radiusSm, style: .continuous)
                        .strokeBorder(recording ? FS.bad.opacity(0.4) : .clear, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

/// Small pill used for the modal's primary actions.
struct SmallCTA: View {
    let title: String
    var ghost: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(FS.sans(13, .semibold))
                .foregroundStyle(ghost ? FS.muted : FS.accentInk)
                .padding(.horizontal, 16)
                .frame(height: 34)
                .background(ghost ? Color.clear : FS.accent,
                            in: RoundedRectangle(cornerRadius: FS.radiusSm, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: FS.radiusSm, style: .continuous)
                        .strokeBorder(ghost ? FS.border : .clear, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}
