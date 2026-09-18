import SwiftUI
import UIKit

@MainActor
final class OGTVArtworkPipeline: ObservableObject {
    static let shared = OGTVArtworkPipeline()

    private let decoded = NSCache<NSURL, UIImage>()
    private var inFlight: [URL: Task<UIImage, Error>] = [:]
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
        session = URLSession(configuration: configuration)
    }

    func image(for url: URL) async throws -> UIImage {
        if let cached = decoded.object(forKey: url as NSURL) { return cached }
        if let task = inFlight[url] { return try await task.value }

        let session = session
        let task = Task<UIImage, Error> {
            for attempt in 0..<3 {
                do {
                    var request = URLRequest(url: url)
                    request.cachePolicy = attempt == 0 ? .returnCacheDataElseLoad : .reloadIgnoringLocalCacheData
                    let (data, response) = try await session.data(for: request)
                    guard let http = response as? HTTPURLResponse,
                          (200..<300).contains(http.statusCode),
                          let image = UIImage(data: data) else {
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
        inFlight[url] = task
        defer { inFlight[url] = nil }
        let image = try await task.value
        decoded.setObject(image, forKey: url as NSURL, cost: image.cgImage.map { $0.bytesPerRow * $0.height } ?? 1)
        return image
    }
}

struct OGTVArtwork: View {
    @EnvironmentObject private var api: APIClient
    @State private var image: UIImage?
    @State private var failed = false
    @State private var imageTitle = ""
    let url: String
    let title: String
    var contentMode: ContentMode = .fill

    var body: some View {
        ZStack {
            OGTVTheme.background
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: contentMode)
                    .id(ObjectIdentifier(image))
                    .transition(.opacity.animation(.easeOut(duration: 0.3)))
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
        .task(id: api.artworkURL(url)) {
            // Keep the previous artwork while loading another image of the
            // same title, but never show a different title's recycled poster.
            if imageTitle != title { image = nil }
            failed = false
            guard let resolved = api.artworkURL(url) else { failed = true; return }
            do {
                let loaded = try await OGTVArtworkPipeline.shared.image(for: resolved)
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
    @State private var index = 0
    @State private var drift = false

    private var usable: [String] {
        var seen = Set<String>()
        return urls.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    var body: some View {
        ZStack {
            OGTVTheme.background
            if !usable.isEmpty {
                let url = usable[index % usable.count]
                OGTVArtwork(url: url, title: title)
                    .scaleEffect(reduceMotion || !motionEnabled ? 1 : (drift ? 1.08 : 1.015))
                    .offset(x: reduceMotion || !motionEnabled ? 0 : (drift ? -28 : 20), y: reduceMotion || !motionEnabled ? 0 : (drift ? -12 : 10))
                    .animation(.easeInOut(duration: max(interval, 30)), value: drift)
                    .transition(.opacity.animation(.easeInOut(duration: 1.4)))
            }
            LinearGradient(
                colors: [Color.black.opacity(0.08), OGTVTheme.background.opacity(0.48), OGTVTheme.background.opacity(0.98)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .task(id: usable) {
            index = 0
            drift = false
            guard !usable.isEmpty else { return }
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: max(interval, 30))) { drift.toggle() }
                if usable.count > 1, let next = api.artworkURL(usable[(index + 1) % usable.count]) {
                    Task { _ = try? await OGTVArtworkPipeline.shared.image(for: next) }
                }
                try? await Task.sleep(for: .seconds(max(interval, 30)))
                guard !Task.isCancelled, usable.count > 1 else { continue }
                withAnimation(.easeInOut(duration: 1.4)) { index = (index + 1) % usable.count }
            }
        }
    }
}
