import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import SideInstaller

/// Settings' colour: reading a hex code, the shades drawn from it for the white
/// pages and for Live Activities, and turning the logo tiles light.
@Suite("App color")
@MainActor
struct AppColorTests {

    /// Colours no preset covers, the hardest to keep readable among them.
    private nonisolated static let awkward = ["000000", "FFFFFF", "000080", "8B0000", "FFFF00", "00FF00", "808080", "050B18"]
        .compactMap(RGBColor.init(hex:))

    private nonisolated static let all = AccentPreset.allCases.map(\.color) + awkward

    @Test("A hex code is read with or without the #, short or full")
    func hexCodes() {
        #expect(RGBColor(hex: "#2669ED") == .standardAccent)
        #expect(RGBColor(hex: " 2669ed\n") == .standardAccent)
        #expect(RGBColor(hex: "#f0a") == RGBColor(255, 0, 170))
        #expect(RGBColor(255, 0, 170).hexDigits == "FF00AA")
        #expect(RGBColor(0, 0, 9).hexDigits == "000009")
        for bad in ["", "#", "12", "12345", "1234567", "GGGGGG", "+12345", "-1", "１２３４５６"] {
            #expect(RGBColor(hex: bad) == nil, "\(bad)")
        }
    }

    @Test("Blue keeps the app's own shades")
    func standardShades() {
        let palette = AccentPalette(.standardAccent)
        #expect(palette.fill.hexDigits == "2669ED")
        #expect(palette.onFill == .white)
        #expect(palette.accent.hexDigits == "60A7FD")
        #expect(palette.shade.hexDigits == "09328F")
        #expect(palette.wash.hexDigits == "09328F")
    }

    @Test("Every colour's shades can be read where they're used", arguments: all)
    func contrast(color: RGBColor) {
        let palette = AccentPalette(color)
        #expect(palette.fill.contrast(with: .card) >= 2)
        #expect(palette.onFill.contrast(with: palette.fill) >= 3)
        for surface in [RGBColor.page, .card, .raised] {
            #expect(palette.accent.contrast(with: surface) >= 4.5)
        }
        #expect(palette.shade.contrast(with: .white) >= 4.5)
        // The page behind the wash still reads as black.
        #expect(palette.wash.contrast(with: .page) <= 2.2)
    }

    /// Everything the app draws on: its pages and cards, and a form's page.
    private nonisolated static let lightSurfaces = [RGBColor.white, .formPage]

    @Test("Every colour's shades can be read on the white pages", arguments: all)
    func lightContrast(color: RGBColor) {
        let palette = LightPalette(color)
        for surface in Self.lightSurfaces {
            #expect(palette.accent.contrast(with: surface) >= 4.5)
        }
        #expect(palette.fill.contrast(with: .white) >= 1.8)
        #expect(palette.onFill.contrast(with: palette.fill) >= 3)
        // Text over the faint patterns still reads.
        #expect(RGBColor.ink.contrast(with: palette.tint) >= 7)
    }

    @Test("The text colours read on every light surface")
    func ink() {
        for surface in Self.lightSurfaces {
            #expect(RGBColor.ink.contrast(with: surface) >= 12)
            #expect(RGBColor.inkMuted.contrast(with: surface) >= 4.5)
        }
    }

    @Test("Blue fills the buttons exactly as it is, under white text")
    func standardLight() {
        let palette = LightPalette(.standardAccent)
        #expect(palette.fill == .standardAccent)
        #expect(palette.onFill == .white)
    }

    @Test("A preset fills a Live Activity exactly as it is")
    func presetsAreExact() {
        for preset in AccentPreset.allCases {
            #expect(AccentPalette(preset.color).fill == preset.color)
        }
        #expect(Set(AccentPreset.allCases.map(\.color)).count == AccentPreset.allCases.count)
    }

    @Test("The picked colour is kept, and the app's own stores nothing")
    func storage() throws {
        let suite = "AppColorTests"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let appColor = AppColor(defaults: defaults)
        #expect(appColor.color == .standardAccent)
        appColor.choose(RGBColor(219, 43, 51))
        #expect(appColor.palette == LightPalette(RGBColor(219, 43, 51)))
        #expect(AppColor(defaults: defaults).color == RGBColor(219, 43, 51))
        appColor.choose(.standardAccent)
        #expect(defaults.string(forKey: AppColor.defaultsKey) == nil)

        defaults.set("not a color", forKey: AppColor.defaultsKey)
        #expect(AppColor(defaults: defaults).color == .standardAccent)
    }

    @Test("A tile's near-black turns white, its glyph and pattern take their colours")
    func lightTile() throws {
        let palette = LightPalette(RGBColor(219, 43, 51))
        let pixels: [RGBColor] = [.page, .black, .white, .artNavy, RGBColor.page.mixed(with: .white, by: 0.5)]
        let result = try #require(LogoTiles.light(image(pixels), glyph: palette.fill, pattern: palette.tint)).pixels()
        #expect(isClose(result[0], .white))
        #expect(isClose(result[1], .white))
        #expect(isClose(result[2], palette.fill))
        #expect(isClose(result[3], palette.tint))
        #expect(isClose(result[4], RGBColor.white.mixed(with: palette.fill, by: 0.5)))
    }

    @Test("Every tile of the app's own is there, and turns light", arguments: LogoTiles.own.sorted())
    func tiles(name: String) throws {
        let light = try #require(LogoTiles.light(name, palette: LightPalette(.standardAccent))?.cgImage).pixels()
        #expect(!light.contains(.page))
        #expect(!light.contains(.artNavy))
        #expect(light.contains(.white))
    }

    @Test("Another app's icon stays as it is")
    func untouched() {
        #expect(LogoTiles.light("SideStoreLogo", palette: LightPalette(.standardAccent)) == nil)
    }

    @Test("A Live Activity from before the colour was picked still reads")
    func oldActivityState() throws {
        let old = Data(#"{"stage":"running","title":"Installing","detail":"","progress":0.5}"#.utf8)
        let state = try JSONDecoder().decode(InstallActivityAttributes.ContentState.self, from: old)
        #expect(state.accent == nil)
    }

    // MARK: Pixels

    private func isClose(_ a: RGBColor, _ b: RGBColor) -> Bool {
        [(a.red, b.red), (a.green, b.green), (a.blue, b.blue)].allSatisfy { abs(Int($0) - Int($1)) <= 2 }
    }

    /// A one-pixel-high image of `colors`.
    private func image(_ colors: [RGBColor]) throws -> CGImage {
        let bytes: [UInt8] = colors.flatMap { [$0.red, $0.green, $0.blue, 255] as [UInt8] }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CGImage(width: colors.count, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: colors.count * 4, space: space,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false,
                                    intent: .defaultIntent))
    }
}

private extension CGImage {
    /// The image's pixels in sRGB, row by row.
    func pixels() throws -> [RGBColor] {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = try #require(context.data).bindMemory(to: UInt8.self, capacity: width * height * 4)
        return stride(from: 0, to: width * height * 4, by: 4).map {
            RGBColor(bytes[$0], bytes[$0 + 1], bytes[$0 + 2])
        }
    }
}
