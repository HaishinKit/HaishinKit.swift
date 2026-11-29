import Foundation

/// A caller-driven snapshot. Rates are bits/second; durations are milliseconds.
/// Transport bytes describe the named accounting layer, never delivery to a viewer.
/// Missing measurements are nil; zero means a measured idle interval.
public struct StreamSessionStatistics: Codable, Sendable, Equatable {
    public var timestampNanos: Int64
    public var totalBytesSent: Int64
    public var totalBytesReceived: Int64
    public var sendBitrate: Double
    public var receiveBitrate: Double
    public var queuedSendBytes: Int64?
    public var transportLayer: String?
    public var capture: StreamCaptureStatistics?
    public var encoding: StreamEncodingStatistics?
    public var roundTripTimeMillis: Double?
    public var roundTripTimeAgeMillis: Int64?
    public var estimatedAvailableBitrate: Int64?
    public var totalPacketsSent: Int64?
    public var totalPacketsReceived: Int64?
    public var totalPacketsLostOnSend: Int64?
    public var totalPacketsLostOnReceive: Int64?
    public var totalPacketsRetransmitted: Int64?
    public var sendBufferDurationMillis: Double?
    public var videoPacketsLost: Int64?
    public var videoPacketLossFraction: Double?
    public var videoJitterMillis: Double?
    public var receiverReportAgeMillis: Int64?
    public var estimatedAvailableBitrateAgeMillis: Int64?

    // Correlates in-flight reads with ordered lifecycle events, without persisting
    // an extra platform-specific field in the shared statistics payload.
    package var connectionAttemptId: String?

    public init(timestampNanos: Int64, totalBytesSent: Int64, totalBytesReceived: Int64,
                sendBitrate: Double, receiveBitrate: Double, queuedSendBytes: Int64? = nil,
                transportLayer: String? = nil) {
        self.timestampNanos = timestampNanos
        self.totalBytesSent = totalBytesSent
        self.totalBytesReceived = totalBytesReceived
        self.sendBitrate = sendBitrate
        self.receiveBitrate = receiveBitrate
        self.queuedSendBytes = queuedSendBytes
        self.transportLayer = transportLayer
    }

    private enum CodingKeys: String, CodingKey {
        case timestampNanos, totalBytesSent, totalBytesReceived, sendBitrate, receiveBitrate
        case queuedSendBytes, transportLayer, capture, encoding, roundTripTimeMillis, roundTripTimeAgeMillis
        case estimatedAvailableBitrate, totalPacketsSent, totalPacketsReceived, totalPacketsLostOnSend
        case totalPacketsLostOnReceive, totalPacketsRetransmitted, sendBufferDurationMillis, videoPacketsLost
        case videoPacketLossFraction, videoJitterMillis, receiverReportAgeMillis, estimatedAvailableBitrateAgeMillis
    }
}

/// Compressed encoder output before muxing/network submission. Generations isolate restarts.
public struct EncodedMediaStatistics: Codable, Sendable, Equatable {
    public var generation: Int64
    public var totalBytes: Int64
    public var totalOutputBuffers: Int64
    public var bitrate: Double?
    public var outputsPerSecond: Double?
    public var intervalMillis: Double?
    public init(generation: Int64, totalBytes: Int64, totalOutputBuffers: Int64, bitrate: Double? = nil, outputsPerSecond: Double? = nil, intervalMillis: Double? = nil) {
        self.generation = generation
        self.totalBytes = totalBytes
        self.totalOutputBuffers = totalOutputBuffers
        self.bitrate = bitrate
        self.outputsPerSecond = outputsPerSecond
        self.intervalMillis = intervalMillis
    }
}

public struct StreamEncodingStatistics: Codable, Sendable, Equatable {
    public var configuredVideoBitrate: Int
    public var configuredAudioBitrate: Int
    public var encoderVideoTargetBitrate: Int
    public var audio: EncodedMediaStatistics?
    public var video: EncodedMediaStatistics?
    public init(configuredVideoBitrate: Int, configuredAudioBitrate: Int, encoderVideoTargetBitrate: Int,
                audio: EncodedMediaStatistics? = nil, video: EncodedMediaStatistics? = nil) {
        self.configuredVideoBitrate = configuredVideoBitrate
        self.configuredAudioBitrate = configuredAudioBitrate
        self.encoderVideoTargetBitrate = encoderVideoTargetBitrate
        self.audio = audio
        self.video = video
    }
}

/// Capture callbacks delivered by AVFoundation, not compositor or encoder delivery.
/// Names match the cross-platform v1 format; a completed request is one captured video buffer.
public struct StreamCaptureStatistics: Codable, Sendable, Equatable {
    public var generation: Int64
    public var completedRequests: Int64
    public var failedRequests: Int64
    public var completedRequestsPerSecond: Double?
    public init(generation: Int64, completedRequests: Int64, failedRequests: Int64, completedRequestsPerSecond: Double? = nil) {
        self.generation = generation
        self.completedRequests = completedRequests
        self.failedRequests = failedRequests
        self.completedRequestsPerSecond = completedRequestsPerSecond
    }
}

package func streamMonotonicTime() -> Int64 {
    Int64(clamping: DispatchTime.now().uptimeNanoseconds)
}

/// Independent of legacy NetworkMonitor intervals and native library resets.
package struct StreamStatisticsSampler: Sendable {
    private var baseline: (time: Int64, sent: Int64, received: Int64)?

    package init() {}

    package mutating func reset(time: Int64 = streamMonotonicTime(), sent: Int64 = 0, received: Int64 = 0) {
        baseline = (time, sent, received)
    }

    package mutating func sample(sent: Int64, received: Int64, queued: Int64?, layer: String,
                                 resetInterval: Bool, time: Int64 = streamMonotonicTime()) -> StreamSessionStatistics? {
        guard let previous = baseline else {
            reset(time: time, sent: sent, received: received)
            return nil
        }
        guard time > previous.time else { return nil }
        guard sent >= previous.sent, received >= previous.received else {
            reset(time: time, sent: sent, received: received)
            return nil
        }
        let seconds = Double(time - previous.time) / 1_000_000_000
        if resetInterval { reset(time: time, sent: sent, received: received) }
        return .init(timestampNanos: time, totalBytesSent: sent, totalBytesReceived: received,
                     sendBitrate: Double(sent - previous.sent) * 8 / seconds,
                     receiveBitrate: Double(received - previous.received) * 8 / seconds,
                     queuedSendBytes: queued, transportLayer: layer)
    }
}

package final class EncodedMediaCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: EncodedMediaStatistics?
    private var nextGeneration: Int64 = 0

    package init() {}

    @discardableResult package func start() -> Int64 {
        lock.withLock {
            nextGeneration += 1
            value = .init(generation: nextGeneration, totalBytes: 0, totalOutputBuffers: 0)
            return nextGeneration
        }
    }

    package func stop() { lock.withLock { value = nil } }
    package var generation: Int64? { lock.withLock { value?.generation } }
    package var snapshot: EncodedMediaStatistics? { lock.withLock { value } }

    package func record(bytes: Int, outputs: Int = 1, generation: Int64) {
        guard bytes > 0, outputs > 0 else { return }
        lock.withLock {
            guard value?.generation == generation else { return }
            value?.totalBytes += Int64(bytes)
            value?.totalOutputBuffers += Int64(outputs)
        }
    }
}

package struct EncodingStatisticsSampler {
    private var baselines: [String: (value: EncodedMediaStatistics, time: Int64)] = [:]

    package mutating func sample(_ key: String, value: EncodedMediaStatistics?, reset: Bool,
                                 time: Int64 = streamMonotonicTime()) -> EncodedMediaStatistics? {
        guard var value else { baselines[key] = nil; return nil }
        let previous = baselines[key]
        if let previous, previous.value.generation == value.generation,
           value.totalBytes >= previous.value.totalBytes, value.totalOutputBuffers >= previous.value.totalOutputBuffers,
           time > previous.time {
            let seconds = Double(time - previous.time) / 1_000_000_000
            value.bitrate = Double(value.totalBytes - previous.value.totalBytes) * 8 / seconds
            value.outputsPerSecond = Double(value.totalOutputBuffers - previous.value.totalOutputBuffers) / seconds
            value.intervalMillis = seconds * 1000
        }
        if previous?.value.generation != value.generation || (previous?.value.totalBytes ?? 0) > value.totalBytes || (previous?.value.totalOutputBuffers ?? 0) > value.totalOutputBuffers || reset {
            baselines[key] = (value, time)
        }
        return value
    }
}
