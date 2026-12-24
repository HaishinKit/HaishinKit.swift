import Foundation

/// This example only initiates outbound SRT connections; it never holds a listening socket.
enum ScreenCaptureEndpoint {
    static func validate(_ url: URL) throws {
        guard url.scheme == "srt" else { return }
        // Match SRTSocketURL: the raw query can contain an unescaped #! stream ID,
        // and later valueless items do not override earlier nonempty values.
        let parts = url.absoluteString.split(separator: "?")
        let query = parts.count > 1 ? parts[1] : ""
        var values: [String: String] = [:]
        for item in query.split(separator: "&") {
            let pair = item.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
        }
        let mode = values["mode"]
        let hasAdapter = values["adapter"] != nil
        guard url.host?.isEmpty == false,
              !url.absoluteString.contains("?") || parts.count > 1,
              mode == "caller" || mode == "client" || (mode == nil && !hasAdapter) else {
            throw NSError(domain: "ScreenCaptureExample", code: 1, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "This screen-sharing example supports SRT caller mode only.", table: "ScreenCapture")
            ])
        }
    }
}
