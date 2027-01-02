import AVFAudio
import CoreMedia
import Foundation
import libdatachannel

protocol RTCTrackDelegate: AnyObject {
    func track(_ track: RTCTrack, readyStateChanged readyState: RTCTrack.ReadyState)
    func track(_ track: RTCTrack, didOutput buffer: CMSampleBuffer)
    func track(_ track: RTCTrack, didOutput buffer: AVAudioCompressedBuffer, when: AVAudioTime)
}

class RTCTrack: RTCChannel {
    enum ReadyState {
        case connecting
        case open
        case closing
        case closed
    }

    let id: Int32
    weak var delegate: (any RTCTrackDelegate)?

    var mid: String {
        do {
            return try CUtil.getString { buffer, size in
                rtcGetTrackMid(id, buffer, size)
            }
        } catch {
            logger.warn(error)
            return ""
        }
    }

    var description: String {
        do {
            return try CUtil.getString { buffer, size in
                rtcGetTrackDescription(id, buffer, size)
            }
        } catch {
            logger.warn(error)
            return ""
        }
    }

    var ssrc: UInt32 {
        do {
            return try CUtil.getUInt32 { buffer, size in
                rtcGetSsrcsForTrack(id, buffer, size)
            }
        } catch {
            logger.warn(error)
            return 0
        }
    }

    private(set) var readyState: ReadyState = .connecting {
        didSet {
            switch readyState {
            case .connecting:
                break
            case .open:
                do {
                    packetizer = try makePacketizer()
                } catch {
                    logger.warn(error)
                }
            case .closing:
                break
            case .closed:
                break
            }
            delegate?.track(self, readyStateChanged: readyState)
        }
    }

    private var packetizer: (any RTPPacketizer)?
    private var receivingPacketizers: [UInt8: any RTPPacketizer] = [:]

    private let statistics: RTCStatisticsCounter?

    init(id: Int32, statistics: RTCStatisticsCounter? = nil) throws {
        self.statistics = statistics
        self.id = id
        try RTCError.check(id)
        do {
            rtcSetUserPointer(id, Unmanaged.passUnretained(self).toOpaque())
            try RTCError.check(rtcSetOpenCallback(id) { _, pointer in
                guard let pointer else { return }
                Unmanaged<RTCTrack>.fromOpaque(pointer).takeUnretainedValue().readyState = .open
            })
            try RTCError.check(rtcSetClosedCallback(id) { _, pointer in
                guard let pointer else { return }
                Unmanaged<RTCTrack>.fromOpaque(pointer).takeUnretainedValue().readyState = .closed
            })
            try RTCError.check(rtcSetMessageCallback(id) { _, bytes, size, pointer in
                guard let bytes, let pointer else { return }
                if 0 <= size {
                    let data = Data(bytes: bytes, count: Int(size))
                    Unmanaged<RTCTrack>.fromOpaque(pointer).takeUnretainedValue().didReceiveMessage(data)
                }
            })
            try RTCError.check(rtcSetErrorCallback(id) { _, error, pointer in
                guard let error, let pointer else { return }
                Unmanaged<RTCTrack>.fromOpaque(pointer).takeUnretainedValue().errorOccurred(String(cString: error))
            })
        } catch {
            rtcDeleteTrack(id)
            throw error
        }
    }

    deinit {
        rtcDeleteTrack(id)
    }

    func send(_ buffer: CMSampleBuffer, runID: UUID) {
        packetizer?.append(buffer, runID: runID) { packet in
            sendRTP(packet.data, video: true)
        }
    }

    func send(_ buffer: AVAudioCompressedBuffer, when: AVAudioTime) {
        packetizer?.append(buffer, when: when) { packet in
            sendRTP(packet.data, video: false)
        }
    }

    func didReceiveMessage(_ message: Data) {
        // RTCP shares this callback when RTP/RTCP multiplexing is negotiated.
        guard message.count >= 2 else { return }
        if (192...223).contains(message[message.startIndex + 1]) {
            statistics?.feedback(message)
            return
        }
        do {
            let packet = try RTPPacket(message, allowPaddingOnly: true)
            statistics?.record(message, outgoing: false, video: false)
            // The local receive description retains all offered codecs. Route by
            // the actual negotiated RTP payload type rather than the offer's first entry.
            let receiver: (any RTPPacketizer)?
            if let existing = receivingPacketizers[packet.payloadType] {
                receiver = existing
            } else {
                receiver = try makePacketizer(payloadType: packet.payloadType)
                receivingPacketizers[packet.payloadType] = receiver
            }
            // Preserve the existing empty-payload behavior of H.264 and Opus.
            guard let receiver, !packet.payload.isEmpty || receiver is RTPVPXPacketizer<RTCTrack> else { return }
            receiver.append(packet)
        } catch {
            logger.warn(error)
        }
    }

    private func sendRTP(_ data: Data, video: Bool) {
        do {
            try send(data)
            statistics?.record(data, outgoing: true, video: video)
        } catch {
            // Preserve the existing send behavior; failed submissions are not counted.
        }
    }

    private func errorOccurred(_ error: String) {
        logger.warn(error)
    }

    private func makePacketizer(payloadType: UInt8? = nil) throws -> (any RTPPacketizer)? {
        let description = try SDPMediaDescription(sdp: description)
        let payload = payloadType ?? description.payload
        var result: (any RTPPacketizer)?
        let rtpmap = description.attributes.compactMap { attr -> (UInt8, String, Int, Int?)? in
            if case let .rtpmap(payload, codec, clock, channel) = attr { return (payload, codec, clock, channel) }
            return nil
        }
        guard let selected = rtpmap.first(where: { $0.0 == payload }) else {
            return nil
        }
        let codec = selected.1.lowercased()
        if codec != "opus", selected.2 != 90000 { return nil }
        switch codec {
        case "opus":
            let packetizer = RTPOpusPacketizer<RTCTrack>(ssrc: ssrc, payloadType: payload)
            packetizer.delegate = self
            result = packetizer
        case "h264":
            let packetizer = RTPH264Packetizer<RTCTrack>(ssrc: ssrc, payloadType: payload)
            packetizer.delegate = self
            result = packetizer
        case "vp8", "vp9":
            let packetizer = RTPVPXPacketizer<RTCTrack>(codec: codec == "vp8" ? .vp8 : .vp9, ssrc: ssrc, payloadType: payload)
            packetizer.delegate = self
            result = packetizer
        default:
            break
        }
        for attribute in description.attributes {
            switch attribute {
            case .fmtp(let fmtpPayload, let params) where fmtpPayload == payload:
                if codec == "vp9" {
                    let profile: Int? = RTPFormatParameter(params)[dynamicMember: "profile-id"]
                    guard profile == nil || profile == 0 else { return nil }
                }
                result?.formatParameter = RTPFormatParameter(params)
            default:
                break
            }
        }
        return result
    }
}

extension RTCTrack: RTPPacketizerDelegate {
    // MARK: RTPPacketizerDelegate
    func packetizer(_ packetizer: some RTPPacketizer, didOutput buffer: CMSampleBuffer) {
        delegate?.track(self, didOutput: buffer)
    }

    func packetizer(_ packetizer: some RTPPacketizer, didOutput buffer: AVAudioCompressedBuffer, when: AVAudioTime) {
        delegate?.track(self, didOutput: buffer, when: when)
    }
}
