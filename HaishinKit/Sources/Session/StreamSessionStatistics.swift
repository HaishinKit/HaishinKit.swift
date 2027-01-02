import Foundation

/// A caller-driven snapshot. Rates are bits/second; durations are milliseconds.
/// Transport bytes describe the named accounting layer, never delivery to a viewer.
/// Missing measurements are nil; zero means a measured idle interval.
public struct StreamSessionStatistics: Codable, Sendable, Equatable {
    /// Monotonic uptime in nanoseconds when observed.
    public var timestampNanos: Int64
    /// Cumulative bytes sent at the reported transport layer.
    public var totalBytesSent: Int64
    /// Cumulative bytes received at the reported transport layer.
    public var totalBytesReceived: Int64
    /// Outgoing rate in bits per second.
    public var sendBitrate: Double
    /// Incoming rate in bits per second.
    public var receiveBitrate: Double
    /// Bytes awaiting transmission, when reported.
    public var queuedSendBytes: Int64?
    /// The accounting boundary for byte counts and rates.
    public var transportLayer: String?
    /// Camera measurements from the optional capture provider.
    public var capture: StreamCaptureStatistics?
    /// Encoder measurements for the associated stream.
    public var encoding: StreamEncodingStatistics?
    /// Transport round-trip time in milliseconds.
    public var roundTripTimeMillis: Double?
    /// Age of the last round-trip measurement in milliseconds.
    public var roundTripTimeAgeMillis: Int64?
    /// Estimated available bandwidth in bits per second.
    public var estimatedAvailableBitrate: Int64?
    /// Cumulative outgoing transport packets.
    public var totalPacketsSent: Int64?
    /// Cumulative incoming transport packets.
    public var totalPacketsReceived: Int64?
    /// Cumulative packet loss observed by the sender.
    public var totalPacketsLostOnSend: Int64?
    /// Cumulative packet loss observed by the receiver.
    public var totalPacketsLostOnReceive: Int64?
    /// Cumulative retransmitted packets.
    public var totalPacketsRetransmitted: Int64?
    /// Media buffered for transmission in milliseconds.
    public var sendBufferDurationMillis: Double?
    /// Cumulative video packet loss from the latest receiver report.
    public var videoPacketsLost: Int64?
    /// Fraction of lost video packets over the reported interval, from zero to one.
    public var videoPacketLossFraction: Double?
    /// Video interarrival jitter in milliseconds.
    public var videoJitterMillis: Double?
    /// Time since the receiver report arrived, in milliseconds.
    public var receiverReportAgeMillis: Int64?
    /// Time since the bandwidth estimate arrived, in milliseconds.
    public var estimatedAvailableBitrateAgeMillis: Int64?

    // Correlates in-flight reads with ordered lifecycle events, without persisting
    // an extra platform-specific field in the shared statistics payload.
    package var connectionAttemptId: String?

    /// Creates a transport snapshot. Optional measurements can be added separately.
    /// - Parameters:
    ///   - timestampNanos: Monotonic uptime in nanoseconds when observed.
    ///   - totalBytesSent: Cumulative bytes sent at the reported transport layer.
    ///   - totalBytesReceived: Cumulative bytes received at the reported transport layer.
    ///   - sendBitrate: Outgoing rate in bits per second.
    ///   - receiveBitrate: Incoming rate in bits per second.
    ///   - queuedSendBytes: Bytes awaiting transmission, when reported.
    ///   - transportLayer: The accounting boundary for byte counts and rates.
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
    /// Counter generation used to isolate restarts.
    public var generation: Int64
    /// Compressed bytes produced in this generation.
    public var totalBytes: Int64
    /// Completed video samples or audio packets in this generation.
    public var totalOutputBuffers: Int64
    /// Measured bitrate in bits per second.
    public var bitrate: Double?
    /// Completed samples or packets per second over the measured interval.
    public var outputsPerSecond: Double?
    /// Measurement duration in milliseconds, if a rate is available.
    public var intervalMillis: Double?

    /// Creates a snapshot from the supplied values.
    /// - Parameters:
    ///   - generation: Counter generation used to isolate restarts.
    ///   - totalBytes: Compressed bytes produced in this generation.
    ///   - totalOutputBuffers: Completed video samples or audio packets in this generation.
    ///   - bitrate: Measured bitrate in bits per second.
    ///   - outputsPerSecond: Completed samples or packets per second over the measured interval.
    ///   - intervalMillis: Measurement duration in milliseconds, if a rate is available.
    public init(generation: Int64, totalBytes: Int64, totalOutputBuffers: Int64, bitrate: Double? = nil, outputsPerSecond: Double? = nil, intervalMillis: Double? = nil) {
        self.generation = generation
        self.totalBytes = totalBytes
        self.totalOutputBuffers = totalOutputBuffers
        self.bitrate = bitrate
        self.outputsPerSecond = outputsPerSecond
        self.intervalMillis = intervalMillis
    }
}

/// The current bitrate settings and measured compressed output of a stream.
public struct StreamEncodingStatistics: Codable, Sendable, Equatable {
    /// Configured video bitrate in bits per second.
    public var configuredVideoBitrate: Int
    /// Configured audio bitrate in bits per second.
    public var configuredAudioBitrate: Int
    /// Requested video encoder target in bits per second.
    public var encoderVideoTargetBitrate: Int
    /// Compressed audio measurements, when available.
    public var audio: EncodedMediaStatistics?
    /// Compressed video measurements, when available.
    public var video: EncodedMediaStatistics?

    /// Creates a snapshot from the supplied values.
    /// - Parameters:
    ///   - configuredVideoBitrate: Configured video bitrate in bits per second.
    ///   - configuredAudioBitrate: Configured audio bitrate in bits per second.
    ///   - encoderVideoTargetBitrate: Requested video encoder target in bits per second.
    ///   - audio: Compressed audio measurements, when available.
    ///   - video: Compressed video measurements, when available.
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
    /// Counter generation used to isolate restarts.
    public var generation: Int64
    /// Number of captured video buffers in this generation.
    public var completedRequests: Int64
    /// Number of dropped camera callbacks in this generation.
    public var failedRequests: Int64
    /// Captured buffers per second over the measured interval.
    public var completedRequestsPerSecond: Double?

    /// Creates a snapshot from the supplied values.
    /// - Parameters:
    ///   - generation: Counter generation used to isolate restarts.
    ///   - completedRequests: Number of captured video buffers in this generation.
    ///   - failedRequests: Number of dropped camera callbacks in this generation.
    ///   - completedRequestsPerSecond: Captured buffers per second over the measured interval.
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
