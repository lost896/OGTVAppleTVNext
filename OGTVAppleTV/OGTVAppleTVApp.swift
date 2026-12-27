import SwiftUI

@main
struct OGTVAppleTVNextApp: App {
    @StateObject private var api = APIClient()
    @StateObject private var playbackLifecycle = PlaybackLifecycle()
    @StateObject private var watchlist = WatchlistStore()

    var body: some Scene {
        WindowGroup {
            OGTVRootView()
                .environmentObject(api)
                .environmentObject(playbackLifecycle)
                .environmentObject(watchlist)
                .preferredColorScheme(.dark)
        }
    }
}
