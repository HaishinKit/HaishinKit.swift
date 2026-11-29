import Foundation

/// This example only initiates outbound SRT connections; it never holds a listening socket.
enum ScreenCaptureEndpoint {
    static func validate(_ url: URL) throws {
        guard url.scheme == "srt" else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let mode = items.last { $0.name == "mode" }?.value
        let hasAdapter = items.contains { $0.name == "adapter" }
        guard url.host?.isEmpty == false,
              mode == "caller" || mode == "client" || (mode == nil && !hasAdapter) else {
            throw NSError(domain: "ScreenCaptureExample", code: 1, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "This screen-sharing example supports SRT caller mode only.", table: "ScreenCapture")
            ])
        }
    }
}
