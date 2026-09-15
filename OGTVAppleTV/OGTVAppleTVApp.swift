import SwiftUI

@main
struct OGTVAppleTVNextApp: App {
    @StateObject private var api = APIClient()
    var body: some Scene {
        WindowGroup {
            OGTVRootView()
                .environmentObject(api)
                .preferredColorScheme(.dark)
        }
    }
}
