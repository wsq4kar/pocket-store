import ImageIO
import SwiftUI
import UIKit

// MARK: - Placeholder

/// What stands in for an icon that is missing, loading or broken: Apple's icon
/// grid on a plain tile, as an app without an icon shows.
struct AppIconTemplate: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.985), Color(white: 0.945)],
                           startPoint: .top, endPoint: .bottom)
            IconGrid()
                .stroke(Theme.ink.opacity(0.16), lineWidth: 0.75)
        }
        .accessibilityHidden(true)
    }
}

/// The grid's lines, circles and diagonals, in proportion to its side.
private struct IconGrid: Shape {
    /// Where the straight lines cross the tile, both ways.
    private static let lines: [CGFloat] = [0.08, 0.36, 0.5, 0.64, 0.92]
    /// The circles' diameters, around the middle.
    private static let circles: [CGFloat] = [0.28, 0.52, 0.84]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for line in Self.lines {
            let x = rect.minX + rect.width * line
            let y = rect.minY + rect.height * line
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
            path.move(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        for circle in Self.circles {
            let width = rect.width * circle
            let height = rect.height * circle
            path.addEllipse(in: CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2,
                                       width: width, height: height))
        }
        return path
    }
}

// MARK: - Loading

/// Icons from the web and out of IPAs, scaled down once and kept: in memory
/// while the app runs, and the web's in Caches too, so they show offline.
@MainActor
final class AppIconLoader {
    static let shared = AppIconLoader()

    private let images = NSCache<NSURL, UIImage>()
    private let session: URLSession

    /// Enough for the largest icon the app draws, 96 points at 3x.
    private nonisolated static let pixels = 288

    private init() {
        let configuration = URLSessionConfiguration.default
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AppIcons", isDirectory: true)
        configuration.urlCache = URLCache(memoryCapacity: 4 * 1_024 * 1_024,
                                          diskCapacity: 64 * 1_024 * 1_024, directory: folder)
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration)
    }

    /// The icon at `url` when it's here already, so a view can draw it at once.
    func cached(_ url: URL) -> UIImage? { images.object(forKey: url as NSURL) }

    /// The icon at `url`: a picture on the web, or the one inside an .ipa file.
    /// Nil when there's none.
    func image(at url: URL) async -> UIImage? {
        if let image = cached(url) { return image }
        let loaded = url.isFileURL ? await Self.icon(inIPA: url) : await download(url)
        guard let loaded else { return nil }
        images.setObject(loaded, forKey: url as NSURL)
        return loaded
    }

    private func download(_ url: URL) async -> UIImage? {
        guard let (data, response) = try? await session.data(from: url) else { return nil }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        return await Task.detached(priority: .utility) { Self.thumbnail(of: data) }.value
    }

    private nonisolated static func icon(inIPA ipa: URL) async -> UIImage? {
        await Task.detached(priority: .utility) { IPAContents.read(ipa)?.icon }.value
    }

    /// The picture in `data`, no larger than it's ever drawn: some sources'
    /// icons are 1024 pixels wide, and a screen can hold dozens.
    private nonisolated static func thumbnail(of data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            .map { UIImage(cgImage: $0) }
    }
}

// MARK: - Icon

/// An app's icon from `url` (its source's picture, or an .ipa file on this
/// iPhone), or the icon template while it loads or when there is none. With
/// `fallback`, that picture is tried when `url` fails (a developer with no
/// GitHub picture shows their app's icon). `round` draws a person's picture in
/// a circle.
struct AppIconView: View {
    private let url: URL?
    private let fallback: URL?
    private let side: CGFloat
    private let round: Bool

    /// What was loaded, and for which address, so a view given another one
    /// doesn't show the last one's icon.
    @State private var loaded: Loaded?

    private struct Loaded {
        let url: URL?
        let image: UIImage
    }

    init(url: URL?, fallback: URL? = nil, side: CGFloat, round: Bool = false) {
        self.url = url
        self.fallback = fallback
        self.side = side
        self.round = round
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: round ? side / 2 : side * 0.225, style: .continuous)
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                AppIconTemplate()
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 1))
        .task(id: url) { await load() }
    }

    private var image: UIImage? {
        if let loaded, loaded.url == url { return loaded.image }
        return url.flatMap { AppIconLoader.shared.cached($0) }
    }

    private func load() async {
        for candidate in [url, fallback].compactMap({ $0 }) {
            if let image = await AppIconLoader.shared.image(at: candidate) {
                loaded = Loaded(url: url, image: image)
                return
            }
        }
    }
}
