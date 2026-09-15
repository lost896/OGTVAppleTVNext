import Foundation

@MainActor
final class OGTVServiceDiscovery: NSObject, @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private var services: [NetService] = []
    private var continuation: CheckedContinuation<URL?, Never>?

    func discover(timeout: TimeInterval = 6) async -> URL? {
        browser.delegate = self
        browser.searchForServices(ofType: "_ogtv._tcp.", inDomain: "local.")
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                self.finish(nil)
            }
        }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout: 4)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let host = sender.hostName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")) else { return }
        finish(URL(string: "http://\(host):\(sender.port)"))
    }

    private func finish(_ url: URL?) {
        guard let continuation else { return }
        self.continuation = nil
        browser.stop()
        continuation.resume(returning: url)
    }
}
