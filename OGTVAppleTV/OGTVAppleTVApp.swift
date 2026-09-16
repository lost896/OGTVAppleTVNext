import SwiftUI

@main
struct OGTVAppleTVNextApp: App {
    @StateObject private var api = APIClient()
    @StateObject private var playbackLifecycle = PlaybackLifecycle()
    var body: some Scene {
        WindowGroup {
            OGTVRootView()
                .environmentObject(api)
                .environmentObject(playbackLifecycle)
                .preferredColorScheme(.dark)
        }
    }
}
