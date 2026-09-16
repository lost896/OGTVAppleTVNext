import SwiftUI
import AVKit
import OSLog
import UIKit

private let playbackLogger = Logger(subsystem: "com.lost896.OGTVAppleTV.next", category: "Playback")

@MainActor
final class PlaybackLifecycle: ObservableObject {
    private var active = false
    private var returnHome = false
    private var inactiveSince: Date?
    private weak var currentPlayer: AVPlayer?
    private var closePlayback: (() -> Void)?

    func begin(close: @escaping () -> Void) {
        active = true
        closePlayback = close
    }
    func attach(_ player: AVPlayer) { currentPlayer = player }
    func end() {
        active = false
        currentPlayer = nil
        closePlayback = nil
    }
    func becameInactive() { inactiveSince = Date() }
    func suspend() {
        guard active else { return }
        returnHome = true
        currentPlayer?.pause()
        let close = closePlayback
        end()
        close?()
    }
    func restoreForeground() -> Bool {
        // Some tvOS interruptions do not deliver a scene background transition.
        // A long interruption must not restore an expired stream session either.
        if active, let inactiveSince, Date().timeIntervalSince(inactiveSince) >= 30 { suspend() }
        inactiveSince = nil
        let home = returnHome
        returnHome = false
        return home
    }
}

func makePlaybackPlayer(response: PlaybackResponse) throws -> AVPlayer {
    guard let url = URL(string: response.streamURL) else { throw URLError(.badURL) }
    // The player item must only use the freshly returned stream_url.
    let item = AVPlayerItem(url: url)
    // The API exposes only the highest-bandwidth HLS rendition on this URL.
    // Keep AVPlayer uncapped and advertise the largest useful tvOS output so
    // it never applies an additional client-side quality ceiling.
    item.preferredPeakBitRate = 0
    item.preferredMaximumResolution = CGSize(width: 7680, height: 4320)
    // Keep several HLS segments ahead of the playhead. The default adaptive
    // buffer was occasionally running dry through the PC proxy, which makes
    // AVPlayer pause and resume from the previous decodable keyframe.
    item.preferredForwardBufferDuration = 60
    let player = AVPlayer(playerItem: item)
    player.automaticallyWaitsToMinimizeStalling = true
    return player
}

@MainActor
func destroyPlaybackPlayer(_ player: inout AVPlayer?) {
    guard let oldPlayer = player else { return }
    player = nil
    oldPlayer.pause()
    oldPlayer.replaceCurrentItem(with: nil)
}

func reliablePlaybackDuration(for player: AVPlayer) -> Double {
    if let duration = player.currentItem?.duration.seconds,
       duration.isFinite, duration > 0 {
        return duration
    }
    if let range = player.currentItem?.seekableTimeRanges.last?.timeRangeValue {
        let end = CMTimeGetSeconds(CMTimeRangeGetEnd(range))
        if end.isFinite, end > 0 { return end }
    }
    if let range = player.currentItem?.loadedTimeRanges.last?.timeRangeValue {
        let end = CMTimeGetSeconds(CMTimeRangeGetEnd(range))
        if end.isFinite, end > 0 { return end }
    }
    return 0
}

struct SystemPlayer: UIViewControllerRepresentable {
    @EnvironmentObject private var api: APIClient
    let player: AVPlayer
    let contentKey: String
    var subtitles: [PlaybackSubtitle] = []
    var mediaTitle: String = ""
    var mediaDescription: String = ""
    var mediaArtworkURL: String = ""
    var onPlaybackEnded: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(
            api: api,
            player: player,
            contentKey: contentKey,
            subtitle: subtitles.first(where: { track in
                let language = track.language?.lowercased() ?? ""
                return language == "en" || language == "eng" || language.hasPrefix("en-") || track.label.lowercased().contains("english")
            }),
            onPlaybackEnded: onPlaybackEnded
        )
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        applyDisplayMetadata()
        controller.player = player
        controller.showsPlaybackControls = true
        if controller.contentOverlayView != nil {
            let infoController = UIViewController()
            infoController.title = "Details"
            infoController.preferredContentSize = CGSize(width: 1500, height: 520)
            let infoArtwork = UIImageView()
            infoArtwork.translatesAutoresizingMaskIntoConstraints = false
            infoArtwork.contentMode = .scaleAspectFit
            let infoTitle = UILabel()
            infoTitle.text = mediaTitle
            infoTitle.font = .systemFont(ofSize: 42, weight: .black)
            infoTitle.textColor = .white
            infoTitle.numberOfLines = 2
            let infoDescription = UILabel()
            infoDescription.text = mediaDescription
            infoDescription.font = .systemFont(ofSize: 25, weight: .semibold)
            infoDescription.textColor = UIColor.white.withAlphaComponent(0.82)
            infoDescription.numberOfLines = 0
            let infoText = UIStackView(arrangedSubviews: [infoTitle, infoDescription])
            infoText.translatesAutoresizingMaskIntoConstraints = false
            infoText.axis = .vertical
            infoText.spacing = 14
            infoController.view.addSubview(infoArtwork)
            infoController.view.addSubview(infoText)
            NSLayoutConstraint.activate([
                infoArtwork.leadingAnchor.constraint(equalTo: infoController.view.leadingAnchor, constant: 50),
                infoArtwork.topAnchor.constraint(equalTo: infoController.view.topAnchor, constant: 24),
                infoArtwork.bottomAnchor.constraint(equalTo: infoController.view.bottomAnchor, constant: -24),
                infoArtwork.widthAnchor.constraint(equalToConstant: 210),
                infoText.leadingAnchor.constraint(equalTo: infoArtwork.trailingAnchor, constant: 36),
                infoText.trailingAnchor.constraint(equalTo: infoController.view.trailingAnchor, constant: -50),
                infoText.bottomAnchor.constraint(equalTo: infoController.view.safeAreaLayoutGuide.bottomAnchor, constant: -40),
                infoText.topAnchor.constraint(greaterThanOrEqualTo: infoController.view.safeAreaLayoutGuide.topAnchor, constant: 30)
            ])
            controller.customInfoViewControllers = [infoController]
            context.coordinator.infoArtworkImageView = infoArtwork
        }
        loadDisplayArtwork(coordinator: context.coordinator)
        context.coordinator.installSubtitleOverlay(in: controller)
        context.coordinator.start()
        return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        applyDisplayMetadata()
        controller.player = player
    }

    private func applyDisplayMetadata() {
        guard let item = player.currentItem else { return }
        var metadata: [AVMetadataItem] = []
        if !mediaTitle.isEmpty {
            let titleItem = AVMutableMetadataItem()
            titleItem.identifier = .commonIdentifierTitle
            titleItem.value = mediaTitle as NSString
            metadata.append(titleItem)
        }
        if !mediaDescription.isEmpty {
            let descriptionItem = AVMutableMetadataItem()
            descriptionItem.identifier = .commonIdentifierDescription
            descriptionItem.value = mediaDescription as NSString
            metadata.append(descriptionItem)
        }
        item.externalMetadata = metadata
    }

    private func loadDisplayArtwork(coordinator: Coordinator) {
        guard !mediaArtworkURL.isEmpty,
              let url = api.artworkURL(mediaArtworkURL) else { return }
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  !data.isEmpty else { return }
            await MainActor.run {
                guard let item = player.currentItem else { return }
                let artworkItem = AVMutableMetadataItem()
                artworkItem.identifier = .commonIdentifierArtwork
                artworkItem.value = data as NSData
                var metadata = item.externalMetadata.filter { $0.identifier != .commonIdentifierArtwork }
                metadata.append(artworkItem)
                item.externalMetadata = metadata
                coordinator.infoArtworkImageView?.image = UIImage(data: data)
            }
        }
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.save()
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject {
        private struct SubtitleCue {
            let start: Double
            let end: Double
            let text: String
        }

        private let api: APIClient
        private let player: AVPlayer
        private let contentKey: String
        private let subtitle: PlaybackSubtitle?
        private let onPlaybackEnded: () -> Void
        private var timeObserver: Any?
        private var subtitleTimeObserver: Any?
        private var statusObservation: NSKeyValueObservation?
        private var itemStatusObservation: NSKeyValueObservation?
        private var itemObservers: [NSObjectProtocol] = []
        private var subtitleLoadTask: Task<Void, Never>?
        private var subtitleCues: [SubtitleCue] = []
        private var subtitlesEnabled: Bool
        private weak var playerController: AVPlayerViewController?
        private weak var subtitleLabel: UILabel?
        private var nativeSubtitleGroup: AVMediaSelectionGroup?
        private var nativeEnglishOption: AVMediaSelectionOption?
        weak var infoArtworkImageView: UIImageView?

        init(
            api: APIClient,
            player: AVPlayer,
            contentKey: String,
            subtitle: PlaybackSubtitle?,
            onPlaybackEnded: @escaping () -> Void
        ) {
            self.api = api
            self.player = player
            self.contentKey = contentKey
            self.subtitle = subtitle
            self.onPlaybackEnded = onPlaybackEnded
            let defaults = UserDefaults.standard
            self.subtitlesEnabled = defaults.object(forKey: "ogtv.subtitles.enabled") as? Bool ?? false
        }

        func installSubtitleOverlay(in controller: AVPlayerViewController) {
            playerController = controller
            guard subtitle != nil, let overlay = controller.contentOverlayView else { return }
            let label = UILabel()
            label.translatesAutoresizingMaskIntoConstraints = false
            label.numberOfLines = 0
            label.textAlignment = .center
            label.font = .systemFont(ofSize: 38, weight: .semibold)
            label.textColor = .white
            label.backgroundColor = .clear
            label.shadowColor = UIColor.black.withAlphaComponent(0.95)
            label.shadowOffset = CGSize(width: 0, height: 2)
            label.isHidden = true
            overlay.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                label.bottomAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.bottomAnchor, constant: -86),
                label.widthAnchor.constraint(lessThanOrEqualTo: overlay.widthAnchor, multiplier: 0.82)
            ])
            subtitleLabel = label
            updateSubtitleMenu()
        }

        func start() {
            timeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 10, preferredTimescale: 600),
                queue: .main
            ) { [weak self] _ in Task { @MainActor in self?.save() } }
            subtitleTimeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.renderSubtitle() }
            }
            loadSubtitles()
            statusObservation = player.observe(\.timeControlStatus, options: [.initial, .old, .new]) { [weak self] _, change in
                Task { @MainActor in
                    guard let self else { return }
                    if change.oldValue == .playing, change.newValue == .paused { self.save() }
                }
            }
            if let item = player.currentItem {
                itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { observedItem, _ in
                    switch observedItem.status {
                    case .readyToPlay:
                        playbackLogger.info("AVPlayerItem ready for \(self.contentKey, privacy: .public)")
                        Task { @MainActor [weak self] in
                            guard let self, let item = self.player.currentItem else { return }
                            await self.disableSubtitles(on: item)
                        }
                    case .failed:
                        playbackLogger.error("AVPlayerItem failed for \(self.contentKey, privacy: .public): \(observedItem.error?.localizedDescription ?? "unknown error", privacy: .public)")
                    case .unknown:
                        playbackLogger.debug("AVPlayerItem status unknown for \(self.contentKey, privacy: .public)")
                    @unknown default:
                        playbackLogger.error("AVPlayerItem returned an unknown status for \(self.contentKey, privacy: .public)")
                    }
                }

                itemObservers.append(NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: item,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        guard let self else { return }
                        self.save(completed: true)
                        self.onPlaybackEnded()
                    }
                })
                itemObservers.append(NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemFailedToPlayToEndTime,
                    object: item,
                    queue: .main
                ) { notification in
                    let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                    playbackLogger.error("Playback failed to end: \(error?.localizedDescription ?? "unknown error", privacy: .public)")
                })
                itemObservers.append(NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemPlaybackStalled,
                    object: item,
                    queue: .main
                ) { _ in
                    playbackLogger.error("Playback stalled for \(self.contentKey, privacy: .public)")
                })
                itemObservers.append(NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemNewAccessLogEntry,
                    object: item,
                    queue: .main
                ) { _ in
                    guard let event = item.accessLog()?.events.last else { return }
                    playbackLogger.info("Access log uri=\(event.uri ?? "unknown", privacy: .public) server=\(event.serverAddress ?? "unknown", privacy: .public) bytes=\(event.numberOfBytesTransferred) observedBitrate=\(event.observedBitrate) indicatedBitrate=\(event.indicatedBitrate)")
                })
                itemObservers.append(NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemNewErrorLogEntry,
                    object: item,
                    queue: .main
                ) { _ in
                    guard let event = item.errorLog()?.events.last else { return }
                    playbackLogger.error("Error log domain=\(event.errorDomain, privacy: .public) status=\(event.errorStatusCode) comment=\(event.errorComment ?? "none", privacy: .public) uri=\(event.uri ?? "unknown", privacy: .public)")
                })
            }
        }

        func save(completed: Bool = false) {
            let duration = reliablePlaybackDuration(for: player)
            let position = completed ? duration : player.currentTime().seconds
            Task { await api.saveWatchProgress(contentKey, position: position, duration: duration) }
        }

        private func disableSubtitles(on item: AVPlayerItem) async {
            do {
                guard let group = try await item.asset.loadMediaSelectionGroup(for: .legible) else {
                    return
                }
                nativeSubtitleGroup = group
                nativeEnglishOption = group.options.first { option in
                    let language = option.extendedLanguageTag?.lowercased() ?? option.locale?.languageCode?.lowercased() ?? ""
                    return language == "en" || language == "eng" || language.hasPrefix("en-") || option.displayName.lowercased().contains("english")
                }
                item.select(subtitlesEnabled ? nativeEnglishOption : nil, in: group)
                renderSubtitle()
                updateSubtitleMenu()
            } catch {
                playbackLogger.error("Could not load subtitle media selections for \(self.contentKey, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }

        private func loadSubtitles() {
            guard let subtitle, let url = URL(string: subtitle.url) else { return }
            subtitleLoadTask?.cancel()
            subtitleLoadTask = Task { @MainActor [weak self] in
                var lastData: Data?
                var hasLoggedFailure = false
                while !Task.isCancelled {
                    do {
                        var request = URLRequest(
                            url: url,
                            cachePolicy: .reloadIgnoringLocalCacheData,
                            timeoutInterval: 15
                        )
                        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                        let (data, response) = try await URLSession.shared.data(for: request)
                        guard !Task.isCancelled else { return }
                        if let response = response as? HTTPURLResponse,
                           (200..<300).contains(response.statusCode),
                           data != lastData,
                           let text = String(data: data, encoding: .utf8) {
                            let cues = Self.parseWebVTT(text)
                            if !cues.isEmpty {
                                self?.subtitleCues = cues
                                self?.renderSubtitle()
                                lastData = data
                                hasLoggedFailure = false
                                playbackLogger.info("Loaded \(cues.count) current subtitle cues for \(self?.contentKey ?? "unknown", privacy: .public)")
                            }
                        }
                    } catch {
                        if !hasLoggedFailure {
                            playbackLogger.error("Subtitle download failed for \(self?.contentKey ?? "unknown", privacy: .public): \(error.localizedDescription, privacy: .public)")
                            hasLoggedFailure = true
                        }
                    }
                    do {
                        try await Task.sleep(nanoseconds: 30_000_000_000)
                    } catch {
                        return
                    }
                }
            }
        }

        private static func parseWebVTT(_ source: String) -> [SubtitleCue] {
            let normalized = source
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let tagPattern = try? NSRegularExpression(pattern: "<[^>]+>")
            return normalized.components(separatedBy: "\n\n").compactMap { block in
                let lines = block.components(separatedBy: "\n")
                guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
                let timing = lines[timingIndex].components(separatedBy: "-->")
                guard timing.count == 2,
                      let start = parseTimestamp(timing[0]),
                      let end = parseTimestamp(timing[1].split(separator: " ").first.map(String.init) ?? timing[1]) else { return nil }
                let rawText = lines.dropFirst(timingIndex + 1).joined(separator: "\n")
                let range = NSRange(rawText.startIndex..<rawText.endIndex, in: rawText)
                let withoutTags = tagPattern?.stringByReplacingMatches(
                    in: rawText,
                    options: [],
                    range: range,
                    withTemplate: ""
                ) ?? rawText
                let text = withoutTags
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .replacingOccurrences(of: "&lt;", with: "<")
                    .replacingOccurrences(of: "&gt;", with: ">")
                    .replacingOccurrences(of: "&nbsp;", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, end > start else { return nil }
                return SubtitleCue(start: start, end: end, text: text)
            }.sorted { $0.start < $1.start }
        }

        private static func parseTimestamp(_ value: String) -> Double? {
            let parts = value.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: ",", with: ".")
                .split(separator: ":")
            guard parts.count == 2 || parts.count == 3 else { return nil }
            let values = parts.compactMap { Double($0) }
            guard values.count == parts.count else { return nil }
            return values.count == 3 ? values[0] * 3600 + values[1] * 60 + values[2] : values[0] * 60 + values[1]
        }

        private func renderSubtitle() {
            guard subtitlesEnabled, nativeEnglishOption == nil, !subtitleCues.isEmpty else {
                subtitleLabel?.isHidden = true
                return
            }
            let timeline = player.currentTime().seconds
            guard timeline.isFinite else {
                subtitleLabel?.isHidden = true
                return
            }
            var low = 0
            var high = subtitleCues.count
            while low < high {
                let middle = (low + high) / 2
                if subtitleCues[middle].end < timeline { low = middle + 1 }
                else { high = middle }
            }
            guard low < subtitleCues.count else {
                subtitleLabel?.isHidden = true
                return
            }
            let cue = subtitleCues[low]
            guard timeline >= cue.start, timeline <= cue.end else {
                subtitleLabel?.isHidden = true
                return
            }
            subtitleLabel?.text = "  \(cue.text)  "
            subtitleLabel?.isHidden = false
        }

        private func setSubtitlesEnabled(_ enabled: Bool) {
            subtitlesEnabled = enabled
            UserDefaults.standard.set(enabled, forKey: "ogtv.subtitles.enabled")
            if let group = nativeSubtitleGroup {
                player.currentItem?.select(enabled ? nativeEnglishOption : nil, in: group)
            }
            renderSubtitle()
            updateSubtitleMenu()
        }

        private func updateSubtitleMenu() {
            guard subtitle != nil || nativeEnglishOption != nil, let controller = playerController else { return }
            if #available(tvOS 15.0, *) {
                let off = UIAction(title: "Off", state: subtitlesEnabled ? .off : .on) { [weak self] _ in
                    Task { @MainActor in self?.setSubtitlesEnabled(false) }
                }
                let english = UIAction(title: "English", state: subtitlesEnabled ? .on : .off) { [weak self] _ in
                    Task { @MainActor in self?.setSubtitlesEnabled(true) }
                }
                let menu = UIMenu(
                    title: "Subtitles · \(subtitlesEnabled ? "English" : "Off")",
                    image: UIImage(systemName: "captions.bubble"),
                    children: [off, english]
                )
                controller.transportBarCustomMenuItems = [menu]
            }
        }

        func stop() {
            if let timeObserver { player.removeTimeObserver(timeObserver) }
            if let subtitleTimeObserver { player.removeTimeObserver(subtitleTimeObserver) }
            subtitleLoadTask?.cancel()
            itemObservers.forEach(NotificationCenter.default.removeObserver)
            statusObservation?.invalidate()
            itemStatusObservation?.invalidate()
            timeObserver = nil
            subtitleTimeObserver = nil
            subtitleLoadTask = nil
            itemObservers = []
            statusObservation = nil
            itemStatusObservation = nil
        }
    }
}
