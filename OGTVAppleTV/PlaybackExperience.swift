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
    player.appliesMediaSelectionCriteriaAutomatically = false
    player.automaticallyWaitsToMinimizeStalling = true
    player.preventsDisplaySleepDuringVideoPlayback = true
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
    // Buffered data is not the full duration; using it can mark a title watched
    // merely because playback has reached the end of the current buffer.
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
    var onPlaybackFailure: (String) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            api: api,
            player: player,
            contentKey: contentKey,
            subtitle: subtitles.first(where: { $0.isEnglish && $0.source == "provider" }) ?? subtitles.first(where: \.isEnglish),
            onPlaybackEnded: onPlaybackEnded,
            onPlaybackFailure: onPlaybackFailure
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
            infoController.preferredContentSize = CGSize(width: 1500, height: 370)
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
            let safe = infoController.view.safeAreaLayoutGuide
            infoController.view.addSubview(infoArtwork)
            infoController.view.addSubview(infoText)
            // Keep both elements centered within the *same* safe-area guide.
            // The native info panel changes size while animating, so anchoring
            // the artwork to the raw view edges and text to the safe area
            // can lift the artwork completely outside the presented region.
            let desiredHeight = infoArtwork.heightAnchor.constraint(equalToConstant: 290)
            desiredHeight.priority = .defaultHigh
            NSLayoutConstraint.activate([
                infoArtwork.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 50),
                infoArtwork.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
                infoArtwork.topAnchor.constraint(greaterThanOrEqualTo: safe.topAnchor, constant: 18),
                infoArtwork.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor, constant: -18),
                infoArtwork.widthAnchor.constraint(equalToConstant: 205),
                desiredHeight,
                infoText.leadingAnchor.constraint(equalTo: infoArtwork.trailingAnchor, constant: 36),
                infoText.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -50),
                infoText.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
                infoText.topAnchor.constraint(greaterThanOrEqualTo: safe.topAnchor, constant: 18),
                infoText.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor, constant: -18)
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
        var metadata = item.externalMetadata.filter { $0.identifier == .commonIdentifierArtwork }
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
        private let api: APIClient
        private let player: AVPlayer
        private let contentKey: String
        private let subtitle: PlaybackSubtitle?
        private let onPlaybackEnded: () -> Void
        private let onPlaybackFailure: (String) -> Void
        private var failureReported = false
        private var stallTask: Task<Void, Never>?
        private var timeObserver: Any?
        private var subtitleTimeObserver: Any?
        private var statusObservation: NSKeyValueObservation?
        private var itemStatusObservation: NSKeyValueObservation?
        private var itemObservers: [NSObjectProtocol] = []
        private var subtitleLoadTask: Task<Void, Never>?
        private var subtitleCues: [CaptionCue] = []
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
            onPlaybackEnded: @escaping () -> Void,
            onPlaybackFailure: @escaping (String) -> Void
        ) {
            self.api = api
            self.player = player
            self.contentKey = contentKey
            self.subtitle = subtitle
            self.onPlaybackEnded = onPlaybackEnded
            self.onPlaybackFailure = onPlaybackFailure
            let defaults = UserDefaults.standard
            self.subtitlesEnabled = defaults.object(forKey: "ogtv.subtitles.enabled.\(contentKey)") as? Bool
                ?? defaults.object(forKey: "ogtv.subtitles.enabled") as? Bool ?? false
        }

        func installSubtitleOverlay(in controller: AVPlayerViewController) {
            playerController = controller
            guard subtitle != nil, let overlay = controller.contentOverlayView else { return }
            let label = UILabel()
            label.translatesAutoresizingMaskIntoConstraints = false
            label.numberOfLines = 0
            label.textAlignment = .center
            let storedScale = UserDefaults.standard.object(forKey: "ogtv.subtitle.scale") as? Double ?? 1.0
            let fontSize = CGFloat(38 * min(max(storedScale, 0.85), 1.6))
            label.font = .systemFont(ofSize: fontSize, weight: .semibold)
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
                    if change.newValue == .playing || change.newValue == .paused { self.stallTask?.cancel() }
                    if change.newValue == .waitingToPlayAtSpecifiedRate { self.monitorStall() }
                }
            }
            if let item = player.currentItem {
                itemObservers.append(NotificationCenter.default.addObserver(
                    forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: item, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, let group = self.nativeSubtitleGroup, self.nativeEnglishOption != nil,
                              let item = self.player.currentItem else { return }
                        self.subtitlesEnabled = item.currentMediaSelection.selectedMediaOption(in: group) != nil
                        UserDefaults.standard.set(self.subtitlesEnabled, forKey: "ogtv.subtitles.enabled.\(self.contentKey)")
                        self.renderSubtitle()
                        self.updateSubtitleMenu()
                    }
                })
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
                        Task { @MainActor [weak self] in self?.reportFailure("The stream could not be loaded. Retry to request a fresh playback link.") }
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
                ) { [weak self] notification in
                    let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                    playbackLogger.error("Playback failed to end: \(error?.localizedDescription ?? "unknown error", privacy: .public)")
                    Task { @MainActor in self?.reportFailure("The stream disconnected. Retry to continue from your saved position.") }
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
            let profileID = api.activeProfile?.id
            Task { await api.saveWatchProgress(contentKey, position: position, duration: duration, profileID: profileID) }
        }

        private func reportFailure(_ message: String) {
            guard !failureReported else { return }
            failureReported = true
            save()
            Task { await api.reportMaintenanceIssue(contentKey, issue: "playback") }
            onPlaybackFailure(message)
        }

        private func monitorStall() {
            guard stallTask == nil || stallTask?.isCancelled == true else { return }
            stallTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(25)) } catch { return }
                guard let self, !Task.isCancelled, self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
                self.reportFailure("The stream has stopped buffering. Retry to renew the connection without starting over.")
            }
        }

        private func disableSubtitles(on item: AVPlayerItem) async {
            do {
                guard let group = try await item.asset.loadMediaSelectionGroup(for: .legible), player.currentItem === item else {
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
                            let cues = CaptionTimeline.parse(text)
                            if !cues.isEmpty {
                                self?.subtitleCues = cues
                                self?.renderSubtitle()
                                lastData = data
                                hasLoggedFailure = false
                                playbackLogger.info("Loaded \(cues.count) current subtitle cues for \(self?.contentKey ?? "unknown", privacy: .public)")
                                return // Freeze cues for this session; never change timing mid-film.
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
            guard let text = CaptionTimeline.text(at: timeline, cues: subtitleCues) else {
                subtitleLabel?.isHidden = true
                return
            }
            if subtitleLabel?.text != text { subtitleLabel?.text = text }
            if subtitleLabel?.isHidden != false { subtitleLabel?.isHidden = false }
        }

        private func setSubtitlesEnabled(_ enabled: Bool) {
            subtitlesEnabled = enabled
            UserDefaults.standard.set(enabled, forKey: "ogtv.subtitles.enabled")
            UserDefaults.standard.set(enabled, forKey: "ogtv.subtitles.enabled.\(contentKey)")
            if let group = nativeSubtitleGroup {
                player.currentItem?.select(enabled ? nativeEnglishOption : nil, in: group)
            }
            renderSubtitle()
            updateSubtitleMenu()
        }

        private func updateSubtitleMenu() {
            guard let controller = playerController else { return }
            // Apple's native English option already controls the exact track
            // used by renderSubtitle; don't show a second, identical menu.
            if nativeEnglishOption != nil || subtitle == nil {
                controller.transportBarCustomMenuItems = []
                return
            }
            if #available(tvOS 15.0, *) {
                let off = UIAction(title: "Off", state: subtitlesEnabled ? .off : .on) { [weak self] _ in
                    Task { @MainActor in self?.setSubtitlesEnabled(false) }
                }
                let english = UIAction(title: "English", state: subtitlesEnabled ? .on : .off) { [weak self] _ in
                    Task { @MainActor in self?.setSubtitlesEnabled(true) }
                }
                let report = UIAction(title: "Report subtitle problem", image: UIImage(systemName: "exclamationmark.bubble")) { [weak self] _ in
                    Task { @MainActor in
                        guard let self else { return }
                        await self.api.reportMaintenanceIssue(self.contentKey, issue: "subtitle")
                    }
                }
                let menu = UIMenu(
                    title: "Subtitles · \(subtitlesEnabled ? "English" : "Off") · \(subtitle?.source ?? "Stream")",
                    image: UIImage(systemName: "captions.bubble"),
                    children: [off, english, report]
                )
                controller.transportBarCustomMenuItems = [menu]
            }
        }

        func stop() {
            stallTask?.cancel()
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
