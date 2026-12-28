import SwiftUI
import UIKit

/// The colour picked in Settings, which the app is drawn in through `Theme`:
/// the one accent on its white pages. Observed, so every view that reads one of
/// `Theme`'s colours in its body redraws as it changes.
@Observable
final class AppColor {
    static let shared = AppColor()

    static let defaultsKey = "accentColor"

    private(set) var color: RGBColor
    /// The shades drawn from `color`.
    private(set) var palette: LightPalette

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let color = defaults.string(forKey: Self.defaultsKey).flatMap(RGBColor.init(hex:)) ?? .standardAccent
        self.color = color
        palette = LightPalette(color)
    }

    func choose(_ newColor: RGBColor) {
        guard newColor != color else { return }
        color = newColor
        palette = LightPalette(newColor)
        // Nothing is stored for the app's own colour, so it follows a new one
        // in a later version.
        if newColor == .standardAccent {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else {
            defaults.set(newColor.hexDigits, forKey: Self.defaultsKey)
        }
    }
}

/// The shades the app draws from the picked colour on its white pages, a job
/// each: the colour itself where it can be, darkened just far enough where it
/// couldn't be read or seen on white.
struct LightPalette: Hashable, Sendable {
    /// Filled areas: the main button and a ticked box.
    let fill: RGBColor
    /// What's drawn on `fill`: white, or the ink on a fill too light for white.
    let onFill: RGBColor
    /// Text, icons and lines on white: at least 4.5:1 on every light surface.
    let accent: RGBColor
    /// The faint patterns and washes behind things.
    let tint: RGBColor

    init(_ color: RGBColor) {
        // A colour as light as the page would hide its buttons.
        let fill = color.darkened { $0.contrast(with: .white) >= 1.8 }
        self.fill = fill
        onFill = fill.contrast(with: .white) >= 3 ? .white : .ink
        accent = fill.darkened { $0.contrast(with: .formPage) >= 4.5 }
        tint = RGBColor.white.mixed(with: fill, by: 0.18)
    }
}

extension RGBColor {
    /// Text on the app's white pages.
    static let ink = RGBColor(14, 18, 27)
    /// Captions, meta and quiet icons: at least 4.5:1 on every light surface.
    static let inkMuted = RGBColor(94, 102, 117)
    /// The page behind a form's white rows, the darkest of the light surfaces.
    static let formPage = RGBColor(244, 246, 250)
}

/// The colours Settings offers with one tap.
enum AccentPreset: CaseIterable, Identifiable {
    case blue, purple, pink, red, orange, yellow, green, teal

    var id: Self { self }

    var color: RGBColor {
        switch self {
        case .blue:   .standardAccent
        case .purple: RGBColor(130, 74, 228)
        case .pink:   RGBColor(219, 44, 135)
        case .red:    RGBColor(219, 43, 51)
        case .orange: RGBColor(249, 125, 20)
        case .yellow: RGBColor(245, 191, 13)
        case .green:  RGBColor(17, 138, 65)
        case .teal:   RGBColor(11, 133, 137)
        }
    }

    var name: String {
        switch self {
        case .blue:   L("Blue")
        case .purple: L("Purple")
        case .pink:   L("Pink")
        case .red:    L("Red")
        case .orange: L("Orange")
        case .yellow: L("Yellow")
        case .green:  L("Green")
        case .teal:   L("Teal")
        }
    }
}

// MARK: - Settings

/// Settings' colour: a small picture of it in use, the presets, and any other
/// colour by its hex code or from the system's colour picker.
struct ColorSections: View {
    /// Observed so labels redraw when the language changes.
    @EnvironmentObject private var loc: Localizer
    /// True while the hex field is being typed in.
    @FocusState private var typing: Bool
    /// What the hex field holds, which may be half typed.
    @State private var hex = AppColor.shared.color.hexDigits

    private var color: RGBColor { AppColor.shared.color }

    var body: some View {
        Section {
            ColorPreview()
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
            HStack(spacing: 0) {
                ForEach(AccentPreset.allCases) { swatch($0) }
            }
            // The outer swatches line up with the rows' text.
            .padding(.horizontal, -4)
            customRow
        } header: {
            Text(L("Main color"))
        }
    }

    private func swatch(_ preset: AccentPreset) -> some View {
        let palette = LightPalette(preset.color)
        let selected = color == preset.color
        return Button {
            typing = false
            AppColor.shared.choose(preset.color)
        } label: {
            Circle()
                .fill(palette.fill.color)
                .overlay {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(palette.onFill.color)
                        .opacity(selected ? 1 : 0)
                        .animation(.smooth(duration: 0.2), value: selected)
                }
                .frame(width: 30, height: 30)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain, sound: .tick)
        .accessibilityLabel(preset.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        // Without this, the swatch picked before can stay marked as selected.
        .accessibilityRemoveTraits(selected ? [] : .isSelected)
    }

    private var customRow: some View {
        HStack(spacing: 12) {
            Text(L("Custom"))
            Spacer(minLength: 8)
            HStack(spacing: 1) {
                Text(verbatim: "#")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(RGBColor.standardAccent.hexDigits, text: $hex)
                    .frame(width: 76)
                    .focused($typing)
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .accessibilityLabel(L("Hex code"))
            }
            .font(.body.monospaced())
            ColorPicker(L("Custom"), selection: pickerColor, supportsOpacity: false)
                .labelsHidden()
        }
        .onChange(of: hex) { _, typed in take(typed) }
        .onChange(of: typing) { _, isTyping in
            if !isTyping { finishTyping() }
        }
        // Tapping the field selects the code, so typing or pasting replaces it
        // instead of adding to one that's already full.
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
            guard let field = note.object as? UITextField, field.text == hex else { return }
            field.selectAll(nil)
        }
        .onChange(of: color) { _, color in hex = color.hexDigits }
    }

    /// The colour picker's selection, which may lie outside sRGB.
    private var pickerColor: Binding<Color> {
        Binding(get: { color.color }, set: { AppColor.shared.choose(RGBColor($0)) })
    }

    /// Keeps the field to six hex digits, and uses them once they're all in.
    private func take(_ typed: String) {
        let digits = String(typed.uppercased().filter { $0.isASCII && $0.isHexDigit }.prefix(6))
        if digits != typed { hex = digits }
        if digits.count == 6, let color = RGBColor(hex: digits) { AppColor.shared.choose(color) }
    }

    /// A short code ("26E") counts once typing ends; anything else goes back
    /// to the colour in use.
    private func finishTyping() {
        if let color = RGBColor(hex: hex) { AppColor.shared.choose(color) }
        hex = color.hexDigits
    }
}

/// A page in miniature: a logo tile, the main button and a quiet one, on a
/// card.
private struct ColorPreview: View {
    var body: some View {
        let tile = RoundedRectangle(cornerRadius: 11, style: .continuous)
        HStack(spacing: 12) {
            LogoArt("AppLogo")
                .frame(width: 42, height: 42)
                .clipShape(tile)
                .overlay(tile.strokeBorder(Theme.hairline, lineWidth: 1))
            VStack(alignment: .leading, spacing: 8) {
                Capsule().fill(Theme.ink).frame(width: 74, height: 7)
                Capsule().fill(Theme.muted.opacity(0.5)).frame(width: 50, height: 6)
            }
            Spacer(minLength: 0)
            button("ellipsis", on: Theme.control, edge: Theme.hairline)
                .foregroundStyle(Theme.ink)
            button("arrow.down", on: Theme.fill, edge: .clear)
                .foregroundStyle(Theme.onFill)
        }
        .padding(14)
        .cardSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(16)
        .background {
            Theme.page.overlay { PageGrid().stroke(Theme.gridLine, lineWidth: 0.5) }
        }
        .clipped()
        .accessibilityHidden(true)
    }

    private func button(_ icon: String, on fill: Color, edge: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Image(systemName: icon)
            .font(.system(size: 15, weight: .semibold))
            .frame(width: 46, height: 36)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(edge, lineWidth: 1))
    }
}

extension View {
    /// Makes a menu picker anew when another colour is picked: UIKit draws its
    /// value, and keeps the tint it was made with. The tint is set here because
    /// a sheet gets a new one from the page behind it only after its own update.
    func redrawsWithAppColor() -> some View {
        tint(Theme.accent).id(AppColor.shared.color)
    }
}

extension RGBColor {
    /// The nearest sRGB colour, without its opacity.
    init(_ color: Color) {
        var (red, green, blue): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: nil)
        func byte(_ value: CGFloat) -> UInt8 { UInt8((min(max(value, 0), 1) * 255).rounded()) }
        self.init(byte(red), byte(green), byte(blue))
    }
}

// MARK: - Logo art

/// A logo tile's art, filling its frame. The app's own tiles are drawn white,
/// their glyph in the colour picked in Settings over a pale pattern of it;
/// another app's icon keeps its colours. Always beside the name of what it
/// stands for, so VoiceOver skips it.
struct LogoArt: View {
    var name: String

    init(_ name: String) { self.name = name }

    var body: some View {
        image
            .resizable()
            .scaledToFill()
            .accessibilityHidden(true)
    }

    private var image: Image {
        LogoTiles.light(name, palette: AppColor.shared.palette).map(Image.init(uiImage:)) ?? Image(name)
    }
}

/// The app's own logo tiles. In the asset catalog they're upstream's: a white
/// glyph and a navy pattern on near-black. Here they're redrawn for the white
/// pages. A new tile goes in `own`, drawn in the same three colours: `page`,
/// `artNavy` and white.
@MainActor
enum LogoTiles {
    nonisolated static let own: Set<String> = [
        "AppLogo", "AppsLogo", "CertsLogo", "DownloadsLogo", "EntitlementsLogo",
        "JITLogo", "LocationLogo", "PairingLogo", "SideBySideLogo", "SourcesLogo",
    ]

    /// The tiles drawn so far, all in `drawnPalette`.
    private static var drawn: [String: UIImage] = [:]
    private static var drawnPalette: LightPalette?

    /// Nil when the asset is right as it is: another app's icon.
    static func light(_ name: String, palette: LightPalette) -> UIImage? {
        guard own.contains(name) else { return nil }
        if palette != drawnPalette {
            drawn = [:]
            drawnPalette = palette
        }
        if let image = drawn[name] { return image }
        guard let art = UIImage(named: name)?.cgImage,
              let image = light(art, glyph: palette.fill, pattern: palette.tint)
                .map(UIImage.init(cgImage:)) else { return nil }
        drawn[name] = image
        return image
    }

    /// `art` with its near-black turned white, its white glyph drawn in `glyph`
    /// and its navy in `pattern`. Every pixel is a mix of those three, so the
    /// shares of each are worked out and mixed again: soft edges stay soft.
    nonisolated static func light(_ art: CGImage, glyph: RGBColor, pattern: RGBColor) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: art.width, height: art.height,
                                      bitsPerComponent: 8, bytesPerRow: art.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(art, in: CGRect(x: 0, y: 0, width: art.width, height: art.height))
        guard let data = context.data else { return nil }

        let black = SIMD3<Float>(.page)
        let navy = SIMD3<Float>(.artNavy) - black
        let white = SIMD3<Float>(.white) - black
        // Dotted with a pixel, these give how much navy and how much white is
        // in it: the inverse of mixing the two over the near-black.
        let (ww, wn, nn) = ((white * white).sum(), (white * navy).sum(), (navy * navy).sum())
        let scale = ww * nn - wn * wn
        let navyShare = (navy * ww - white * wn) / scale
        let whiteShare = (white * nn - navy * wn) / scale

        let paper = SIMD3<Float>(repeating: 255)
        let toPattern = SIMD3<Float>(pattern) - paper
        let toGlyph = SIMD3<Float>(glyph) - paper

        let count = art.width * art.height * 4
        let bytes = data.bindMemory(to: UInt8.self, capacity: count)
        for i in stride(from: 0, to: count, by: 4) {
            let pixel = SIMD3<Float>(Float(bytes[i]), Float(bytes[i + 1]), Float(bytes[i + 2])) - black
            // A black darker than the page's comes out below zero.
            let inPattern = min(max((pixel * navyShare).sum(), 0), 1)
            let inGlyph = min(max((pixel * whiteShare).sum(), 0), 1)
            let mixed = (paper + toPattern * inPattern + toGlyph * inGlyph).rounded(.toNearestOrEven)
                .clamped(lowerBound: .zero, upperBound: paper)
            bytes[i] = UInt8(mixed.x)
            bytes[i + 1] = UInt8(mixed.y)
            bytes[i + 2] = UInt8(mixed.z)
        }
        return context.makeImage()
    }
}

private extension SIMD3<Float> {
    init(_ color: RGBColor) {
        self.init(Float(color.red), Float(color.green), Float(color.blue))
    }
}
