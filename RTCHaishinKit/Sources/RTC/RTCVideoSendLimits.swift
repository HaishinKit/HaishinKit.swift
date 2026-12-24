import Foundation
import HaishinKit

/// Receiver limits for one VP8/VP9 media section. Never parse audio or another MID's fmtp.
struct RTCVideoSendLimits: Sendable {
    let maxFrameRate: Double?
    let maxFrameSize: Double?

    init(maxFrameRate: Double?, maxFrameSize: Double?) {
        self.maxFrameRate = maxFrameRate
        self.maxFrameSize = maxFrameSize
    }

    init(sdp: String, mid: String, codec: VideoCodecType) throws {
        let lines = sdp.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n").map(String.init)
        var sections: [[String]] = []
        for line in lines {
            if line.hasPrefix("m=") { sections.append([line]) }
            else if !sections.isEmpty { sections[sections.count - 1].append(line) }
        }
        guard let section = sections.first(where: { $0.contains("a=mid:\(mid)") }),
              let media = section.first?.split(separator: " "), media.count >= 4,
              media[0] == "m=video", media[1] != "0",
              !section.contains("a=inactive"), !section.contains("a=sendonly") else {
            throw RTCStream.Error.remoteVideoLimitExceeded("The peer did not accept the outgoing video track.")
        }
        let name = codec == .vp8 ? "vp8/90000" : "vp9/90000"
        let payloads = Set(media.dropFirst(3).map(String.init))
        let payload = section.compactMap { line -> String? in
            guard line.hasPrefix("a=rtpmap:") else { return nil }
            let fields = line.dropFirst("a=rtpmap:".count).split(separator: " ")
            guard fields.count == 2, fields[1].lowercased() == name, payloads.contains(String(fields[0])) else { return nil }
            return String(fields[0])
        }.first
        guard let payload else {
            throw RTCStream.Error.remoteVideoLimitExceeded("The peer did not accept the selected VP8/VP9 codec.")
        }
        var values: [String: String] = [:]
        for line in section where line.hasPrefix("a=fmtp:\(payload) ") {
            for pair in line.dropFirst("a=fmtp:\(payload) ".count).split(separator: ";") {
                let fields = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard fields.count == 2 else { continue }
                let key = fields[0].lowercased()
                guard values[key] == nil else { throw RTCStream.Error.remoteVideoLimitExceeded("Duplicate video receiver limit: \(key).") }
                values[key] = fields[1]
            }
        }
        func limit(_ key: String) throws -> Double? {
            guard let text = values[key] else { return nil }
            guard let number = Double(text), number.isFinite, number > 0, number.rounded() == number else {
                throw RTCStream.Error.remoteVideoLimitExceeded("Invalid video receiver limit: \(key).")
            }
            return number
        }
        maxFrameRate = try limit("max-fr")
        maxFrameSize = try limit("max-fs")
        if codec == .vp9, let profile = values["profile-id"], profile != "0" {
            throw RTCStream.Error.remoteVideoLimitExceeded("Only VP9 profile 0 is supported.")
        }
    }

    func validate(_ settings: VideoCodecSettings) throws {
        let width = Double(settings.videoSize.width)
        let height = Double(settings.videoSize.height)
        let rate = settings.expectedFrameRate ?? 30
        guard width.isFinite, height.isFinite, width > 0, height > 0, rate.isFinite, rate > 0 else {
            throw RTCStream.Error.remoteVideoLimitExceeded("Video dimensions and frame rate must be finite and positive.")
        }
        if let maxFrameSize {
            let macroblocks = ceil(width / 16) * ceil(height / 16)
            // RFC 7741/9628 additionally bound each dimension to sqrt(max-fs * 8) macroblocks.
            let dimension = sqrt(maxFrameSize * 8)
            guard macroblocks <= maxFrameSize, ceil(width / 16) <= dimension, ceil(height / 16) <= dimension else {
                throw RTCStream.Error.remoteVideoLimitExceeded("Video dimensions exceed the peer's max-fs=\(maxFrameSize).")
            }
        }
        if let maxFrameRate, rate > maxFrameRate {
            throw RTCStream.Error.remoteVideoLimitExceeded("Expected frame rate exceeds the peer's max-fr=\(maxFrameRate).")
        }
    }
}
