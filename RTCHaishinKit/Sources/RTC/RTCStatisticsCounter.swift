import Foundation
import HaishinKit

/// Counts raw RTP submitted to/received from libdatachannel, excluding RTCP, ICE,
/// DTLS/SRTP overhead, data channels and native retransmissions. Not wire delivery.
final class RTCStatisticsCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var sent: Int64 = 0
    private var received: Int64 = 0
    private var sentPackets: Int64 = 0
    private var receivedPackets: Int64 = 0
    private var localSSRCs: [UInt32: Bool] = [:]
    private var sampler = StreamStatisticsSampler()
    private var videoLoss: Int64?
    private var videoFraction: Double?
    private var videoJitter: Double?
    private var reportTime: Int64?
    private var availableBitrate: Int64?
    private var bitrateTime: Int64?
    private var stateObserver: (@Sendable (RTCPeerConnection.ConnectionState, Int64) -> Void)?

    init(time: Int64 = streamMonotonicTime()) { sampler.reset(time: time) }

    func observeState(_ observer: @Sendable @escaping (RTCPeerConnection.ConnectionState, Int64) -> Void) {
        lock.withLock { stateObserver = observer }
    }

    func stateChanged(_ state: RTCPeerConnection.ConnectionState) {
        let callback = lock.withLock { stateObserver }
        callback?(state, streamMonotonicTime())
    }

    func record(_ data: Data, outgoing: Bool, video: Bool) {
        guard data.count >= 12, data.byte(0) >> 6 == 2 else { return }
        lock.withLock {
            if outgoing {
                sent += Int64(data.count)
                sentPackets += 1
                localSSRCs[data.word(8)] = video
            } else {
                received += Int64(data.count)
                receivedPackets += 1
            }
        }
    }

    func feedback(_ data: Data, now: Int64 = streamMonotonicTime()) {
        lock.withLock {
            var offset = 0
            while offset + 4 <= data.count {
                guard data.byte(offset) >> 6 == 2 else { return }
                let size = ((Int(data.byte(offset + 2)) << 8 | Int(data.byte(offset + 3))) + 1) * 4
                guard size >= 4, offset + size <= data.count else { return }
                let count = Int(data.byte(offset) & 31)
                let type = data.byte(offset + 1)
                if type == 200 || type == 201 {
                    let start = type == 200 ? 28 : 8
                    guard start + count * 24 <= size else { return }
                    for index in 0..<count {
                        let block = offset + start + index * 24
                        guard localSSRCs[data.word(block)] == true else { continue }
                        let raw = Int64(data.byte(block + 5)) << 16 | Int64(data.byte(block + 6)) << 8 | Int64(data.byte(block + 7))
                        videoLoss = raw & 0x800000 == 0 ? raw : raw - 0x1000000
                        videoFraction = Double(data.byte(block + 4)) / 256
                        videoJitter = Double(data.word(block + 12)) / 90
                        reportTime = now
                    }
                }
                if type == 206, count == 15, size >= 20,
                   data.word(offset + 12) == 0x52454d42 {
                    let sources = Int(data.byte(offset + 16))
                    guard 20 + sources * 4 <= size else { return }
                    let matches = (0..<sources).contains { localSSRCs[data.word(offset + 20 + $0 * 4)] != nil }
                    if matches {
                        let exponent = Int(data.byte(offset + 17) >> 2)
                        let mantissa = Int(data.byte(offset + 17) & 3) << 16 | Int(data.byte(offset + 18)) << 8 | Int(data.byte(offset + 19))
                        let value = Double(mantissa) * pow(2, Double(exponent))
                        if value > 0, value < Double(Int64.max) {
                            availableBitrate = Int64(value)
                            bitrateTime = now
                        }
                    }
                }
                offset += size
            }
        }
    }

    func snapshot(resetInterval: Bool, now: Int64 = streamMonotonicTime()) -> StreamSessionStatistics? {
        lock.withLock {
            guard var result = sampler.sample(sent: sent, received: received, queued: nil, layer: "rtp_pre_srtp", resetInterval: resetInterval, time: now) else { return nil }
            result.totalPacketsSent = sentPackets
            result.totalPacketsReceived = receivedPackets
            result.videoPacketsLost = videoLoss
            result.videoPacketLossFraction = videoFraction
            result.videoJitterMillis = videoJitter
            result.receiverReportAgeMillis = reportTime.map { max(0, now - $0) / 1_000_000 }
            result.estimatedAvailableBitrate = availableBitrate
            result.estimatedAvailableBitrateAgeMillis = bitrateTime.map { max(0, now - $0) / 1_000_000 }
            // The Swift RTP path does not expose sent SR timestamps or transport RTT.
            // Never substitute SCTP's peer RTT for media RTT.
            return result
        }
    }
}

private extension Data {
    func byte(_ offset: Int) -> UInt8 { self[startIndex + offset] }
    func word(_ offset: Int) -> UInt32 {
        UInt32(byte(offset)) << 24 | UInt32(byte(offset + 1)) << 16 | UInt32(byte(offset + 2)) << 8 | UInt32(byte(offset + 3))
    }
}
