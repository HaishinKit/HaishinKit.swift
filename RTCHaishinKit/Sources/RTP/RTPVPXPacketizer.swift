import AVFAudio
import CoreMedia
import Foundation
import HaishinKit

/// RFC 7741 VP8 and RFC 9628 VP9, with single-spatial-layer, 8-bit output.
final class RTPVPXPacketizer<T: RTPPacketizerDelegate>: RTPPacketizer {
    enum Codec: Sendable, CaseIterable {
        case vp8, vp9
        var codecType: CMVideoCodecType { self == .vp8 ? VideoCodecType.vp8.rawValue : VideoCodecType.vp9.rawValue }
    }

    let ssrc: UInt32
    private var sourceEpoch = VideoPlaybackTimeline.newSource()
    let payloadType: UInt8
    let codec: Codec
    weak var delegate: T?
    var formatParameter = RTPFormatParameter()
    private var sequenceNumber: UInt16 = 0
    private var pictureID: UInt16 = 0
    private var lastReceivedTimestamp: UInt32?
    private var extendedTimestamp: Int64 = 0
    private var sendOrigin: CMTime?
    private var frame = Data()
    private var frameTimestamp: UInt32?
    private var expectedSequence: UInt16?
    private var receivingSSRC: UInt32?
    private var lastSourcePacketAt: TimeInterval?
    private var lastFramePacketAt: TimeInterval?
    private var sourceTimestampAnchor: (rtp: UInt32, pts: Int64)?
    private var formatDescription: CMFormatDescription?
    private var needsKeyframe = true
    private static var maximumFrameBytes: Int { 16 * 1024 * 1024 }
    private lazy var jitterBuffer = makeJitterBuffer()

    private func makeJitterBuffer() -> RTPJitterBuffer<RTPVPXPacketizer> {
        let buffer = RTPJitterBuffer<RTPVPXPacketizer>()
        buffer.delegate = self
        return buffer
    }

    init(codec: Codec, ssrc: UInt32, payloadType: UInt8) {
        self.codec = codec
        self.ssrc = ssrc
        self.payloadType = payloadType
    }

    func append(_ packet: RTPPacket) {
        append(packet, now: Date.timeIntervalSinceReferenceDate)
    }

    func append(_ packet: RTPPacket, now: TimeInterval) {
        guard packet.payloadType == payloadType else { return }
        if receivingSSRC == nil, packet.payload.isEmpty { return }
        if let receivingSSRC, receivingSSRC != packet.ssrc {
            // A silent source may be replaced on the same MID. Do not mix two
            // active SSRCs; a replacement must start a frame and obtain a valid keyframe.
            if let previous = lastSourcePacketAt, now < previous { lastSourcePacketAt = now; return }
            guard let previous = lastSourcePacketAt, now.isFinite, now - previous >= 1,
                  let descriptor = descriptor(packet.payload), descriptor.start else { return }
            sourceEpoch = VideoPlaybackTimeline.newSource()
            sourceTimestampAnchor = nil
            if let previousFrame = lastFramePacketAt {
                let elapsed = CMTime(seconds: max(0, now - previousFrame), preferredTimescale: 90000)
                guard elapsed.isNumeric, elapsed.value >= 0, extendedTimestamp <= Int64.max - elapsed.value else { return }
                sourceTimestampAnchor = (packet.timestamp, extendedTimestamp + elapsed.value)
            }
            lastReceivedTimestamp = nil
            formatDescription = nil
            expectedSequence = nil
            needsKeyframe = true
            resetFrame()
            jitterBuffer = makeJitterBuffer()
        }
        receivingSSRC = packet.ssrc
        if !packet.payload.isEmpty { lastSourcePacketAt = now }
        jitterBuffer.append(packet, now: now)
    }

    func append(_ sample: CMSampleBuffer, lambda: (RTPPacket) -> Void) {
        guard sample.formatDescription?.mediaSubType.rawValue == codec.codecType,
              sample.presentationTimeStamp.isNumeric, let block = sample.dataBuffer else { return }
        let count = CMBlockBufferGetDataLength(block)
        guard count > 0, count <= Self.maximumFrameBytes else { return }
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { pointer in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: pointer.baseAddress!)
        }
        guard status == noErr else { return }
        let origin = sendOrigin ?? sample.presentationTimeStamp
        let elapsed = CMTimeConvertScale(CMTimeSubtract(sample.presentationTimeStamp, origin), timescale: 90000, method: .default)
        guard elapsed.isNumeric, elapsed.value >= 0 else { return }
        let header = frameHeader(bytes)
        if case .invalid = header { return }
        sendOrigin = origin
        send(bytes, keyframe: header.isKeyframe, time: UInt32(truncatingIfNeeded: elapsed.value), lambda: lambda)
    }

    private func send(_ bytes: Data, keyframe: Bool, time: UInt32, lambda: (RTPPacket) -> Void) {
        let count = bytes.count
        let headerSize = codec == .vp8 ? 1 : 3
        var offset = 0
        while offset < count {
            let length = min(1200 - headerSize, count - offset)
            let first = offset == 0
            let last = offset + length == count
            var payload: Data
            switch codec {
            case .vp8:
                payload = Data([first ? 0x10 : 0x00]) // S=1, partition 0 starts the frame.
            case .vp9:
                let flags: UInt8 = 0x80 | (keyframe ? 0 : 0x40) | (first ? 0x08 : 0) | (last ? 0x04 : 0)
                payload = Data([flags, 0x80 | UInt8(pictureID >> 8), UInt8(pictureID & 0xff)])
            }
            payload.append(bytes[offset..<(offset + length)])
            lambda(.init(version: 2, padding: false, extension: false, cc: 0, marker: last,
                         payloadType: payloadType, sequenceNumber: sequenceNumber, timestamp: time, ssrc: ssrc, payload: payload))
            sequenceNumber &+= 1
            offset += length
        }
        pictureID = (pictureID &+ 1) & 0x7fff
    }

    func append(_ buffer: AVAudioCompressedBuffer, when: AVAudioTime, lambda: (RTPPacket) -> Void) {}

    private func decode(_ packet: RTPPacket) {
        if let expectedSequence, expectedSequence != packet.sequenceNumber {
            resetFrame()
            needsKeyframe = true
        }
        expectedSequence = packet.sequenceNumber &+ 1
        if packet.padding && packet.payload.isEmpty { return }
        guard let descriptor = descriptor(packet.payload) else {
            resetFrame()
            needsKeyframe = true
            return
        }
        // Higher spatial layers cannot be decoded by the registered profile-0 adapter.
        guard descriptor.spatialLayer == 0 else { return }
        if frameTimestamp != nil, frameTimestamp != packet.timestamp {
            resetFrame()
            needsKeyframe = true
        }
        if descriptor.start {
            if frameTimestamp != nil { needsKeyframe = true }
            frame.removeAll(keepingCapacity: true)
            frameTimestamp = packet.timestamp
        }
        guard frameTimestamp == packet.timestamp else { return }
        guard frame.count + packet.payload.count - descriptor.offset <= Self.maximumFrameBytes else {
            resetFrame()
            needsKeyframe = true
            return
        }
        frame.append(packet.payload.dropFirst(descriptor.offset))
        guard codec == .vp8 ? packet.marker : descriptor.end else { return }
        defer { resetFrame() }
        let header = frameHeader(frame)
        switch header {
        case .invalid:
            needsKeyframe = true
            return
        case .keyframe(let width, let height):
            var description: CMFormatDescription?
            guard CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: codec.codecType,
                width: width, height: height, extensions: nil, formatDescriptionOut: &description) == noErr else {
                needsKeyframe = true
                return
            }
            formatDescription = description
            needsKeyframe = false
        case .delta:
            break
        }
        guard !needsKeyframe, let formatDescription, let block = frame.makeBlockBuffer() else { return }
        var size = frame.count
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: presentationTime(packet.timestamp), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: formatDescription,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
            sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { return }
        sample.isNotSync = !header.isKeyframe
        VideoPlaybackTimeline.setSource(sourceEpoch, on: sample)
        lastFramePacketAt = lastSourcePacketAt
        delegate?.packetizer(self, didOutput: sample)
    }

    private func resetFrame() {
        frame.removeAll(keepingCapacity: true)
        frameTimestamp = nil
    }

    private struct Descriptor {
        let offset: Int
        let start: Bool
        let end: Bool
        let spatialLayer: UInt8
    }

    private func descriptor(_ data: Data) -> Descriptor? {
        guard let header = data.first else { return nil }
        var offset = 1
        func read() -> UInt8? {
            guard offset < data.count else { return nil }
            defer { offset += 1 }
            return data[offset]
        }
        switch codec {
        case .vp8:
            if header & 0x80 != 0 {
                guard let flags = read() else { return nil }
                if flags & 0x80 != 0 {
                    guard let picture = read() else { return nil }
                    if picture & 0x80 != 0, read() == nil { return nil }
                }
                if flags & 0x40 != 0, read() == nil { return nil }
                if flags & 0x30 != 0, read() == nil { return nil }
            }
            guard offset < data.count else { return nil }
            return Descriptor(offset: offset, start: header & 0x10 != 0 && header & 0x07 == 0, end: false, spatialLayer: 0)
        case .vp9:
            let flexible = header & 0x10 != 0
            guard !flexible || header & 0x80 != 0 else { return nil }
            if header & 0x80 != 0 {
                guard let picture = read() else { return nil }
                if picture & 0x80 != 0, read() == nil { return nil }
            }
            var spatialLayer: UInt8 = 0
            if header & 0x20 != 0 {
                guard let layer = read() else { return nil }
                spatialLayer = (layer >> 1) & 7
                if !flexible, read() == nil { return nil }
            }
            if flexible && header & 0x40 != 0 {
                var more = true
                var references = 0
                while more {
                    guard references < 3, let reference = read(), reference >> 1 != 0 else { return nil }
                    more = reference & 1 != 0
                    references += 1
                }
            }
            if header & 0x02 != 0 {
                guard let structure = read() else { return nil }
                if structure & 0x10 != 0 {
                    for _ in 0..<(((structure >> 5) & 7) + 1) {
                        for _ in 0..<4 { guard read() != nil else { return nil } }
                    }
                }
                if structure & 0x08 != 0 {
                    guard let count = read() else { return nil }
                    for _ in 0..<count {
                        guard let group = read() else { return nil }
                        for _ in 0..<((group >> 2) & 3) { guard read() != nil else { return nil } }
                    }
                }
            }
            guard offset < data.count else { return nil }
            return Descriptor(offset: offset, start: header & 0x08 != 0, end: header & 0x04 != 0, spatialLayer: spatialLayer)
        }
    }

    private enum FrameHeader {
        case invalid
        case delta
        case keyframe(Int32, Int32)
        var isKeyframe: Bool { if case .keyframe = self { return true }; return false }
    }

    private func presentationTime(_ value: UInt32) -> CMTime {
        if let previous = lastReceivedTimestamp {
            extendedTimestamp += Int64(Int32(bitPattern: value &- previous))
        } else if let anchor = sourceTimestampAnchor {
            extendedTimestamp = anchor.pts + Int64(Int32(bitPattern: value &- anchor.rtp))
            sourceTimestampAnchor = nil
        } else {
            extendedTimestamp = Int64(value)
        }
        lastReceivedTimestamp = value
        return CMTime(value: extendedTimestamp, timescale: 90000)
    }

    // A multi-frame superframe needs separate RTP pictures/PictureIDs. Only
    // recognize a complete index whose little-endian sizes cover the payload;
    // the same marker byte can occur at the end of an ordinary single frame.
    private func isMultiFrameSuperframe(_ bytes: Data) -> Bool {
        guard let marker = bytes.last, marker & 0xe0 == 0xc0 else { return false }
        let count = Int(marker & 7) + 1
        let magnitude = Int((marker >> 3) & 3) + 1
        let indexSize = 2 + count * magnitude
        guard count > 1, bytes.count >= indexSize else { return false }
        let indexStart = bytes.count - indexSize
        guard bytes[indexStart] == marker else { return false }
        var offset = indexStart + 1
        var total = 0
        for _ in 0..<count {
            var size: UInt64 = 0
            for shift in 0..<magnitude {
                size |= UInt64(bytes[offset]) << (shift * 8)
                offset += 1
            }
            guard size > 0, size <= UInt64(indexStart - total) else { return false }
            total += Int(size)
        }
        return total == indexStart
    }

    private func frameHeader(_ bytes: Data) -> FrameHeader {
        func dimensions(_ width: Int32, _ height: Int32) -> FrameHeader {
            // Match the software encoder's supported pixel budget. This bounds
            // keyframe admission, not all possible VP9 inter-frame resizes.
            guard width > 0, height > 0, Int64(width) * Int64(height) <= 16_777_216 else { return .invalid }
            return .keyframe(width, height)
        }
        switch codec {
        case .vp8:
            guard bytes.count >= 3 else { return .invalid }
            if bytes[0] & 1 != 0 { return .delta }
            guard bytes.count >= 10, bytes[3..<6] == Data([0x9d, 0x01, 0x2a]) else { return .invalid }
            return dimensions(Int32(bytes[6]) | Int32(bytes[7] & 0x3f) << 8,
                              Int32(bytes[8]) | Int32(bytes[9] & 0x3f) << 8)
        case .vp9:
            guard !isMultiFrameSuperframe(bytes) else { return .invalid }
            var bit = 0
            func read(_ count: Int) -> Int? {
                guard bit + count <= bytes.count * 8 else { return nil }
                var value = 0
                for _ in 0..<count { value = (value << 1) | Int((bytes[bit / 8] >> (7 - bit % 8)) & 1); bit += 1 }
                return value
            }
            guard read(2) == 2, read(2) == 0, let showExisting = read(1) else { return .invalid }
            if showExisting == 1 { return read(3) == nil ? .invalid : .delta }
            guard let frameType = read(1), read(1) != nil, read(1) != nil else { return .invalid }
            if frameType == 1 { return .delta }
            guard read(24) == 0x498342, let space = read(3), space != 7, read(1) != nil,
                  let width = read(16), let height = read(16) else { return .invalid }
            return dimensions(Int32(width + 1), Int32(height + 1))
        }
    }

}

extension RTPVPXPacketizer: RTPJitterBufferDelegate {
    func jitterBufferDidRestart(_ buffer: RTPJitterBuffer<RTPVPXPacketizer>) {
        sourceEpoch = VideoPlaybackTimeline.newSource()
        lastReceivedTimestamp = nil
        sourceTimestampAnchor = nil
        expectedSequence = nil
        needsKeyframe = true
        formatDescription = nil
        resetFrame()
    }
    func jitterBuffer(_ buffer: RTPJitterBuffer<RTPVPXPacketizer>, sequenced: RTPPacket) { decode(sequenced) }
}
