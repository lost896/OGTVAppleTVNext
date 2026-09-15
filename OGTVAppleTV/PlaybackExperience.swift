import SwiftUI
import AVKit

struct PlaybackExperience: UIViewControllerRepresentable {
    let player: AVPlayer
    let title: String
    let description: String
    let subtitles: [PlaybackSubtitle]
    let close: () -> Void

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = true
        controller.allowsPictureInPicturePlayback = false
        controller.updatesNowPlayingInfoCenter = true
        let info = UIViewController()
        info.title = "Details"
        info.preferredContentSize = CGSize(width: 1500, height: 500)
        let titleLabel = UILabel(); titleLabel.text = title; titleLabel.font = .systemFont(ofSize: 42, weight: .black); titleLabel.textColor = .white; titleLabel.numberOfLines = 2
        let descriptionLabel = UILabel(); descriptionLabel.text = description; descriptionLabel.font = .systemFont(ofSize: 25, weight: .regular); descriptionLabel.textColor = UIColor.white.withAlphaComponent(0.82); descriptionLabel.numberOfLines = 0
        let stack = UIStackView(arrangedSubviews: [titleLabel, descriptionLabel]); stack.axis = .vertical; stack.spacing = 16; stack.translatesAutoresizingMaskIntoConstraints = false
        info.view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: info.view.leadingAnchor, constant: 70),
            stack.trailingAnchor.constraint(equalTo: info.view.trailingAnchor, constant: -70),
            stack.bottomAnchor.constraint(equalTo: info.view.safeAreaLayoutGuide.bottomAnchor, constant: -44),
            stack.topAnchor.constraint(greaterThanOrEqualTo: info.view.safeAreaLayoutGuide.topAnchor, constant: 36)
        ])
        controller.customInfoViewControllers = [info]
        context.coordinator.install(in: controller)
        return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) { controller.player = player }
    func makeCoordinator() -> Coordinator { Coordinator(player: player, subtitles: subtitles, close: close) }
    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) { coordinator.stop() }

    final class Coordinator: NSObject {
        let player: AVPlayer; let subtitles: [PlaybackSubtitle]; let close: () -> Void
        private var observer: Any?
        init(player: AVPlayer, subtitles: [PlaybackSubtitle], close: @escaping () -> Void) { self.player = player; self.subtitles = subtitles; self.close = close }
        func install(in controller: AVPlayerViewController) {
            observer = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main) { [weak self] _ in self?.close() }
            if #available(tvOS 15.0, *), !subtitles.isEmpty { controller.transportBarCustomMenuItems = [UIMenu(title: "Subtitles", image: UIImage(systemName: "captions.bubble"), children: [UIAction(title: "English", state: .on) { _ in }])] }
        }
        func stop() { if let observer { NotificationCenter.default.removeObserver(observer) }; observer = nil; player.pause() }
    }
}
