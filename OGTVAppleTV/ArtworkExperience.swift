import SwiftUI
import UIKit
import ImageIO

@MainActor
final class OGTVArtworkPipeline: ObservableObject {
    static let shared = OGTVArtworkPipeline()

    private let decoded = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage, Error>] = [:]
    private var paletteCache: [URL: CinemaPalette] = [:]
    private let session: URLSession

    private init() {
        decoded.countLimit = 450
        decoded.totalCostLimit = 240 * 1024 * 1024
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(
            memoryCapacity: 96 * 1024 * 1024,
            diskCapacity: 2 * 1024 * 1024 * 1024,
            diskPath: "ogtv-next-artwork"
        )
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = 20
        configuration.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: configuration)
    }

    func image(for url: URL, maxPixelSize: Int = 720) async throws -> UIImage {
        let pixels = max(128, min(2160, maxPixelSize))
        let cacheKey = "\(url.absoluteString)|\(pixels)"
        if let cached = decoded.object(forKey: cacheKey as NSString) { return cached }
        if let task = inFlight[cacheKey] { return try await task.value }

        let session = session
        let task = Task<UIImage, Error> {
            for attempt in 0..<3 {
                do {
                    var request = URLRequest(url: url)
                    request.cachePolicy = attempt == 0 ? .returnCacheDataElseLoad : .reloadIgnoringLocalCacheData
                    let (data, response) = try await session.data(for: request)
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                        throw URLError(.badServerResponse)
                    }
                    // Decode a display-sized bitmap away from the main actor.
                    // The original compressed artwork remains in URLCache.
                    let image = await Task.detached(priority: .utility) { () -> UIImage? in
                        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
                        let options: [CFString: Any] = [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceShouldCacheImmediately: true,
                            kCGImageSourceThumbnailMaxPixelSize: pixels
                        ]
                        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
                        return UIImage(cgImage: thumbnail)
                    }.value
                    guard let image else {
                        session.configuration.urlCache?.removeCachedResponse(for: request)
                        throw URLError(.cannotDecodeContentData)
                    }
                    return image
                } catch {
                    if attempt == 2 { throw error }
                    try await Task.sleep(for: .milliseconds(350 * (attempt + 1)))
                }
            }
            throw URLError(.cannotDecodeContentData)
        }
        inFlight[cacheKey] = task
        defer { inFlight[cacheKey] = nil }
        let image = try await task.value
        decoded.setObject(image, forKey: cacheKey as NSString, cost: image.cgImage.map { $0.bytesPerRow * $0.height } ?? 1)
        return image
    }

    func palette(for url: URL) async throws -> CinemaPalette {
        if let cached = paletteCache[url] { return cached }
        let image = try await image(for: url, maxPixelSize: 1920)
        try Task.checkCancellation()
        let palette = CinemaColorExtractor.palette(from: image)
        paletteCache[url] = palette
        return palette
    }

    func clearCaches() {
        decoded.removeAllObjects()
        paletteCache.removeAll()
        session.configuration.urlCache?.removeAllCachedResponses()
    }
}

struct OGTVArtwork: View {
    @EnvironmentObject private var api: APIClient
    @Environment(\.posterMotionActive) private var posterMotionActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var posterDrift = false

    private var animatePoster: Bool { posterMotionActive && !reduceMotion }
    @State private var image: UIImage?
    @State private var failed = false
    @State private var imageTitle = ""
    let url: String
    let title: String
    var contentMode: ContentMode = .fill
    var maxPixelSize: Int = 720

    private var imageID: ObjectIdentifier? {
        image.map { ObjectIdentifier($0) }
    }

    var body: some View {
        ZStack {
            OGTVTheme.background
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: contentMode)
                    // A small off-centre zoom adds a gentle pan within the
                    // existing poster mask; the title and focus ring stay still.
                    .scaleEffect(posterDrift ? 1.12 : 1, anchor: UnitPoint(x: 0.32, y: 0.38))
                    .id(ObjectIdentifier(image))
                    .transition(.opacity)
            } else if failed {
                VStack(spacing: 12) {
                    Image(systemName: "sparkles.tv")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(OGTVTheme.accent.opacity(0.72))
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white.opacity(0.72))
                        .padding(.horizontal, 12)
                }
            } else {
                ProgressView().tint(OGTVTheme.accent)
            }
        }
        .animation(.easeInOut(duration: 0.38), value: imageID)
        .task(id: animatePoster) {
            guard animatePoster else {
                withAnimation(.easeOut(duration: 0.25)) { posterDrift = false }
                return
            }
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: 8)) { posterDrift.toggle() }
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
            }
        }
        .task(id: api.artworkURL(url)) {
            // Keep the previous artwork while loading another image of the
            // same title, but never show a different title's recycled poster.
            if imageTitle != title { image = nil }
            failed = false
            guard let resolved = api.artworkURL(url) else { failed = true; return }
            do {
                let loaded = try await OGTVArtworkPipeline.shared.image(for: resolved, maxPixelSize: maxPixelSize)
                try Task.checkCancellation()
                image = loaded
                imageTitle = title
            }
            catch is CancellationError { }
            catch { if !Task.isCancelled { failed = true } }
        }
    }
}

struct CinematicBackground: View {
    @EnvironmentObject private var api: APIClient
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("ogtv.background.motion") private var motionEnabled = true
    @AppStorage("ogtv.background.interval") private var interval = 40.0
    let urls: [String]
    let title: String
    var style: CinemaAtmosphereStyle = .ambient
    var active: Bool = true
    var rotationSeconds: Double? = nil
    var highResolution = false
    var pauseMotion = false
    @State private var index = 0
    @State private var drift = false
    @State private var palette: CinemaPalette = .brand

    private var usable: [String] {
        var seen = Set<String>()
        return urls.map { raw in
            guard highResolution, let url = URL(string: raw),
                  ["image.tmdb.org", "img.xcdn.to"].contains(url.host?.lowercased() ?? ""),
                  url.path.hasPrefix("/t/p/"), !url.lastPathComponent.isEmpty else { return raw }
            // TMDB offers a TV-appropriate 1280px backdrop and original
            // artwork. Use the original only for full-screen backgrounds.
            return "https://image.tmdb.org/t/p/original/\(url.lastPathComponent)"
        }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private var currentURL: String {
        usable.isEmpty ? "" : usable[index % usable.count]
    }

    private var resolvedCurrentURL: URL? {
        api.artworkURL(currentURL)
    }

    private var effectiveInterval: Double { max(rotationSeconds ?? interval, rotationSeconds == nil ? 30 : 8) }

    private struct RotationKey: Hashable {
        let urls: [String]
        let active: Bool
        let seconds: Int
    }

    private var rotationKey: RotationKey {
        RotationKey(urls: usable, active: active && !pauseMotion, seconds: Int(effectiveInterval))
    }

    var body: some View {
        GeometryReader { viewport in
            // Image aspect ratios must never affect the size proposed to
            // the foreground. Render every slide into this same viewport.
            ZStack {
                OGTVTheme.background
                if !usable.isEmpty {
                    OGTVArtwork(url: currentURL, title: title, maxPixelSize: 1920)
                        .frame(width: viewport.size.width, height: viewport.size.height)
                        .clipped()
                        .scaleEffect(reduceMotion || !motionEnabled ? 1 : (drift ? 1.08 : 1.04))
                        .offset(
                            x: reduceMotion || !motionEnabled ? 0 : (drift ? -20 : 20),
                            y: reduceMotion || !motionEnabled ? 0 : (drift ? -10 : 10)
                        )
                        .animation(.easeInOut(duration: effectiveInterval), value: drift)
                }
                CinemaAtmosphereView(palette: palette, style: style, active: active, suspended: pauseMotion)
                    .frame(width: viewport.size.width, height: viewport.size.height)
                LinearGradient(
                    colors: [Color.black.opacity(0.44), .clear],
                    startPoint: .top,
                    endPoint: .center
                )
                LinearGradient(
                    colors: [palette.secondaryColor.opacity(0.18), .clear],
                    startPoint: .topTrailing,
                    endPoint: .center
                )
                LinearGradient(
                    colors: [Color.black.opacity(0.14), OGTVTheme.background.opacity(0.54), OGTVTheme.background.opacity(0.98)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(width: viewport.size.width, height: viewport.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .task(id: rotationKey) {
            guard active, !pauseMotion, !usable.isEmpty else { return }
            if index >= usable.count { index = 0 }
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: effectiveInterval)) { drift.toggle() }
                if usable.count > 1, let next = api.artworkURL(usable[(index + 1) % usable.count]) {
                    Task { _ = try? await OGTVArtworkPipeline.shared.image(for: next, maxPixelSize: 1920) }
                }
                do {
                    try await Task.sleep(for: .seconds(effectiveInterval))
                } catch {
                    return
                }
                guard !Task.isCancelled, usable.count > 1 else { continue }
                withAnimation(.easeInOut(duration: 1.4)) {
                    index = (index + 1) % usable.count
                }
            }
        }
        .task(id: resolvedCurrentURL) {
            guard let url = resolvedCurrentURL else {
                palette = .brand
                return
            }
            do {
                let loaded = try await OGTVArtworkPipeline.shared.palette(for: url)
                try Task.checkCancellation()
                withAnimation(.easeInOut(duration: 1.1)) { palette = loaded }
            } catch {
                // Keep the previous palette. The brand palette is the fallback.
            }
        }
    }
}
