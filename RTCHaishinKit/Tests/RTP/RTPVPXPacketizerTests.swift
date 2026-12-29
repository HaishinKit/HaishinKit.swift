import AVFoundation
import HaishinKit
import Testing
import VPXHaishinKit
@testable import RTCHaishinKit

@Suite struct RTPVPXPacketizerTests {
    final class Output: RTPPacketizerDelegate {
        var video: [CMSampleBuffer] = []
        func packetizer(_ packetizer: some RTPPacketizer, didOutput buffer: CMSampleBuffer) { video.append(buffer) }
        func packetizer(_ packetizer: some RTPPacketizer, didOutput buffer: AVAudioCompressedBuffer, when: AVAudioTime) {}
    }

    @Test(arguments: RTPVPXPacketizer<Output>.Codec.allCases)
    func encodedFramesSurviveRtpAndDecode(codec: RTPVPXPacketizer<Output>.Codec) throws {
        let format: VPXVideoCodecSettings.Format = codec == .vp8 ? .vp8 : .vp9
        let encoder = try VPXVideoEncoder(settings: .init(videoSize: CGSize(width: 64, height: 64), bitRate: 300_000, format: format))
        defer { encoder.invalidate() }
        let decoder = try VPXVideoDecoder(format: format)
        defer { decoder.invalidate() }
        let sender = RTPVPXPacketizer<Output>(codec: codec, ssrc: 12, payloadType: 100)
        let receiver = RTPVPXPacketizer<Output>(codec: codec, ssrc: 12, payloadType: 100)
        let output = Output()
        receiver.delegate = output
        for index in 0..<3 {
            let image = try image(value: UInt8(60 + index * 20))
            var description: CMFormatDescription?
            #expect(CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image, formatDescriptionOut: &description) == noErr)
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: CMTime(value: Int64(index), timescale: 30), decodeTimeStamp: .invalid)
            var input: CMSampleBuffer?
            #expect(CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image, formatDescription: try #require(description), sampleTiming: &timing, sampleBufferOut: &input) == noErr)
            let samples = try encoder.encode(try #require(input))
            for sample in samples { sender.append(sample) { receiver.append($0) } }
        }
        #expect(output.video.count == 3)
        for (index, sample) in output.video.enumerated() {
            #expect(sample.presentationTimeStamp == CMTime(value: Int64(index * 3000), timescale: 90000))
            #expect(sample.isNotSync == (index != 0))
            let decoded = try decoder.decode(sample)
            let pixels = try #require(decoded.first?.imageBuffer)
            #expect(pixels.width == 64)
            #expect(pixels.height == 64)
        }
    }

    @Test(arguments: RTPVPXPacketizer<Output>.Codec.allCases)
    func sendingResumesBeforeOriginalPTSAndKeepsRounding(codec: RTPVPXPacketizer<Output>.Codec) throws {
        let sender = RTPVPXPacketizer<Output>(codec: codec, ssrc: 9, payloadType: 96)
        var timestamps: [UInt32] = []
        for position: Int64 in [100_000, 100_002, 0, 2] {
            let frame = try sample(keyframe(codec), codec: codec, time: CMTime(value: position, timescale: 100_000))
            sender.append(frame) { timestamps.append($0.timestamp) }
        }
        #expect(timestamps == [0, 2, 3, 5])
    }

    @Test(arguments: RTPVPXPacketizer<Output>.Codec.allCases)
    func fragmentsReorderWithoutChangingCompressedBytes(codec: RTPVPXPacketizer<Output>.Codec) throws {
        let bytes = keyframe(codec) + Data(repeating: 0x56, count: 5000)
        let sample = try sample(bytes, codec: codec, time: .zero)
        let sender = RTPVPXPacketizer<Output>(codec: codec, ssrc: 9, payloadType: 96)
        var packets: [RTPPacket] = []
        sender.append(sample) { packets.append($0) }
        #expect(packets.count > 3)
        #expect(packets.allSatisfy { $0.payload.count <= 1200 })
        #expect(packets.dropLast().allSatisfy { !$0.marker } && packets.last?.marker == true)
        let receiver = RTPVPXPacketizer<Output>(codec: codec, ssrc: 9, payloadType: 96)
        let output = Output()
        receiver.delegate = output
        receiver.append(packets[0])
        receiver.append(packets[2])
        receiver.append(packets[1])
        for packet in packets.dropFirst(3) { receiver.append(packet) }
        #expect(output.video.count == 1)
        let block = try #require(output.video.first?.dataBuffer)
        var actual = Data(count: bytes.count)
        let status = actual.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: $0.baseAddress!) }
        #expect(status == noErr && actual == bytes)
    }

    @Test(arguments: RTPVPXPacketizer<Output>.Codec.allCases)
    func lostFragmentWaitsForANewKeyframe(codec: RTPVPXPacketizer<Output>.Codec) throws {
        let sender = RTPVPXPacketizer<Output>(codec: codec, ssrc: 9, payloadType: 96)
        var packets: [RTPPacket] = []
        sender.append(try sample(keyframe(codec) + Data(repeating: 0x56, count: 7000), codec: codec, time: .zero)) { packets.append($0) }
        let receiver = RTPVPXPacketizer<Output>(codec: codec, ssrc: 9, payloadType: 96)
        let output = Output()
        receiver.delegate = output
        for (index, packet) in packets.enumerated() where index != 1 { receiver.append(packet) }
        #expect(output.video.isEmpty)
        var deltaPackets = 0
        sender.append(try sample(codec == .vp8 ? Data([1, 0, 0]) : Data([0x86]), codec: codec,
            time: CMTime(value: 1, timescale: 30), delta: true)) {
            deltaPackets += 1
            receiver.append($0)
        }
        #expect(deltaPackets > 0)
        #expect(output.video.isEmpty)
        sender.append(try sample(keyframe(codec), codec: codec, time: CMTime(value: 2, timescale: 30))) { receiver.append($0) }
        #expect(output.video.count == 1)
    }

    @Test func truncatedAndExtendedDescriptorsAreBoundsChecked() {
        for codec in RTPVPXPacketizer<Output>.Codec.allCases {
            let receiver = RTPVPXPacketizer<Output>(codec: codec, ssrc: 9, payloadType: 96)
            let output = Output()
            receiver.delegate = output
            let payloads: [Data] = codec == .vp8 ? [Data(), Data([0x90]), Data([0x90, 0xf0, 0x80])] : [Data(), Data([0x8c]), Data([0x2e, 0, 0, 0x18])]
            for (index, payload) in payloads.enumerated() {
                receiver.append(.init(version: 2, padding: false, extension: false, cc: 0, marker: true, payloadType: 96, sequenceNumber: UInt16(index), timestamp: 0, ssrc: 9, payload: payload))
            }
            #expect(output.video.isEmpty)
        }
    }

    @Test func optionalDescriptorFieldsAreRemovedFromCompressedFrames() {
        for codec in RTPVPXPacketizer<Output>.Codec.allCases {
            let receiver = RTPVPXPacketizer<Output>(codec: codec, ssrc: 9, payloadType: 96)
            let output = Output()
            receiver.delegate = output
            // VP8: long PictureID, TL0PICIDX, T/K. VP9: long PictureID,
            // layer indices, one-layer SS resolution and one picture-group entry.
            let descriptor: [UInt8] = codec == .vp8 ? [0x90, 0xf0, 0x80, 1, 0, 0] : [0xae, 0x80, 1, 0, 0, 0x18, 0, 64, 0, 64, 1, 0]
            receiver.append(.init(version: 2, padding: false, extension: false, cc: 0, marker: true, payloadType: 96,
                sequenceNumber: 65535, timestamp: 90000, ssrc: 9, payload: Data(descriptor) + keyframe(codec)))
            #expect(output.video.count == 1)
        }
    }

    @Test func vp8ReservedPartitionBitIsIgnored() {
        let output = Output()
        let receiver = RTPVPXPacketizer<Output>(codec: .vp8, ssrc: 9, payloadType: 96)
        receiver.delegate = output
        receiver.append(packet(Data([0x18]) + keyframe(.vp8), sequence: 0))
        #expect(output.video.count == 1)
    }

    @Test(arguments: RTPVPXPacketizer<Output>.Codec.allCases)
    func paddingDoesNotInvalidateTheFollowingDelta(codec: RTPVPXPacketizer<Output>.Codec) throws {
        let output = Output()
        let receiver = RTPVPXPacketizer<Output>(codec: codec, ssrc: 9, payloadType: 96)
        receiver.delegate = output
        receiver.append(packet(Data([codec == .vp8 ? 0x10 : 0x0c]) + keyframe(codec), sequence: 0), now: 0)
        let wire = Data([0xa0, 96, 0, 1, 0, 1, 95, 144, 0, 0, 0, 9, 0, 0, 0, 4])
        receiver.append(try RTPPacket(wire, allowPaddingOnly: true), now: 0.01)
        receiver.append(packet(codec == .vp8 ? Data([0x10, 1, 0, 0]) : Data([0x4c, 0x86]), sequence: 2), now: 0.02)
        #expect(output.video.count == 2)
        #expect(output.video.last?.isNotSync == true)
    }

    @Test(arguments: RTPVPXPacketizer<Output>.Codec.allCases)
    func aSilentSourceCanBeReplacedWithoutMixingSsrcs(codec: RTPVPXPacketizer<Output>.Codec) {
        let output = Output()
        let receiver = RTPVPXPacketizer<Output>(codec: codec, ssrc: 9, payloadType: 96)
        receiver.delegate = output
        let key = Data([codec == .vp8 ? 0x10 : 0x0c]) + keyframe(codec)
        receiver.append(packet(key, sequence: 0), now: 0)
        func replacement(_ payload: Data, sequence: UInt16, timestamp: UInt32) -> RTPPacket {
            .init(version: 2, padding: false, extension: false, cc: 0, marker: true, payloadType: 96,
                  sequenceNumber: sequence, timestamp: timestamp, ssrc: 77, payload: payload)
        }
        receiver.append(replacement(key, sequence: 50000, timestamp: 300), now: 0.5)
        #expect(output.video.count == 1) // The current source is still active.
        let delta = codec == .vp8 ? Data([0x10, 1, 0, 0]) : Data([0x4c, 0x86])
        receiver.append(replacement(delta, sequence: 50001, timestamp: 300), now: 1.1)
        #expect(output.video.count == 1) // Switch, but wait for the new keyframe.
        receiver.append(replacement(key, sequence: 50002, timestamp: 3300), now: 1.2)
        #expect(output.video.count == 2)
        if output.video.count == 2 {
            let gap = output.video[1].presentationTimeStamp.seconds - output.video[0].presentationTimeStamp.seconds
            #expect(abs(gap - (1.1 + 1.0 / 30)) < 0.0001)
        }
        receiver.append(packet(key, sequence: 1), now: 1.3)
        #expect(output.video.count == 2) // Late packets from the old source stay isolated.
    }

    @Test(arguments: RTPVPXPacketizer<Output>.Codec.allCases)
    func timestampsRemainContinuousAcrossRtpWrap(codec: RTPVPXPacketizer<Output>.Codec) {
        let output = Output()
        let receiver = RTPVPXPacketizer<Output>(codec: codec, ssrc: 9, payloadType: 96)
        receiver.delegate = output
        let header = Data([codec == .vp8 ? 0x10 : 0x0c])
        receiver.append(packet(header + keyframe(codec), sequence: 0, timestamp: 0xfffff000))
        receiver.append(packet(header + keyframe(codec), sequence: 1, timestamp: 0x1000))
        #expect(output.video.count == 2)
        if output.video.count == 2 {
            #expect(output.video[1].presentationTimeStamp - output.video[0].presentationTimeStamp == CMTime(value: 8192, timescale: 90000))
        }
    }

    @Test(arguments: RTPVPXPacketizer<Output>.Codec.allCases)
    func oversizedKeyframesRearmTheKeyframeGate(codec: RTPVPXPacketizer<Output>.Codec) {
        let output = Output()
        let receiver = RTPVPXPacketizer<Output>(codec: codec, ssrc: 9, payloadType: 96)
        receiver.delegate = output
        let header = Data([codec == .vp8 ? 0x10 : 0x0c])
        receiver.append(packet(header + keyframe(codec), sequence: 0))
        let huge = codec == .vp8 ? Data([0x10, 0, 0, 0x9d, 1, 0x2a, 0xff, 0x3f, 0xff, 0x3f]) : vp9Keyframe(width: 65536, height: 65536)
        receiver.append(packet(header + huge, sequence: 1))
        receiver.append(packet(header + (codec == .vp8 ? Data([1, 0, 0]) : Data([0x86])), sequence: 2))
        #expect(output.video.count == 1)
        receiver.append(packet(header + keyframe(codec), sequence: 3))
        #expect(output.video.count == 2)
    }

    @Test func incompatibleVp9ProfilesAndMalformedKeyframesAreRejectedInBothDirections() throws {
        var profile2 = keyframe(.vp9)
        profile2[0] = 0x92
        let sender = RTPVPXPacketizer<Output>(codec: .vp9, ssrc: 9, payloadType: 96)
        var sent: [RTPPacket] = []
        sender.append(try sample(profile2, codec: .vp9, time: .zero)) { sent.append($0) }
        sender.append(try sample(Data([0x96]), codec: .vp9, time: .zero, delta: true)) { sent.append($0) }
        #expect(sent.isEmpty)
        sender.append(try sample(Data([0x86]), codec: .vp9, time: .zero)) { sent.append($0) }
        #expect(sent.first?.payload.first.map { $0 & 0x40 != 0 } == true)
        let output = Output()
        let receiver = RTPVPXPacketizer<Output>(codec: .vp9, ssrc: 9, payloadType: 96)
        receiver.delegate = output
        receiver.append(packet(Data([0x0c]) + keyframe(.vp9), sequence: 0))
        receiver.append(packet(Data([0x0c]) + profile2, sequence: 1))
        receiver.append(packet(Data([0x4c, 0x86]), sequence: 2))
        #expect(output.video.count == 1)
        receiver.append(packet(Data([0x0c]) + keyframe(.vp9), sequence: 3))
        receiver.append(packet(Data([0x0c, 0x82]), sequence: 4))
        receiver.append(packet(Data([0x4c, 0x86]), sequence: 5))
        #expect(output.video.count == 2)
    }

    @Test func vp9MultiFrameSuperframesAreNotSentAsOnePicture() throws {
        let sender = RTPVPXPacketizer<Output>(codec: .vp9, ssrc: 9, payloadType: 96)
        let key = keyframe(.vp9)
        let delta = Data([0x86])
        var packets: [RTPPacket] = []
        // Two frame sizes, one byte each, bracketed by matching markers.
        let superframe = key + delta + Data([0xc1, UInt8(key.count), UInt8(delta.count), 0xc1])
        sender.append(try sample(superframe, codec: .vp9, time: .zero)) { packets.append($0) }
        #expect(packets.isEmpty)
        // A trailing marker, a mismatched index, or sizes not covering the
        // payload must not cause false detection of a valid superframe index.
        for suffix in [Data([0xc1]), Data([0xc0, 9, 1, 0xc1]), Data([0xc1, 8, 1, 0xc1])] {
            packets.removeAll()
            sender.append(try sample(key + delta + suffix, codec: .vp9, time: .zero)) { packets.append($0) }
            #expect(!packets.isEmpty)
        }
    }

    private func packet(_ payload: Data, sequence: UInt16, timestamp: UInt32 = 90000) -> RTPPacket {
        .init(version: 2, padding: false, extension: false, cc: 0, marker: true, payloadType: 96,
              sequenceNumber: sequence, timestamp: timestamp, ssrc: 9, payload: payload)
    }

    private func vp9Keyframe(width: Int, height: Int) -> Data {
        var bits: [UInt8] = []
        for (value, count) in [(0x82, 8), (0x498342, 24), (2, 4), (width - 1, 16), (height - 1, 16)] {
            for shift in (0..<count).reversed() { bits.append(UInt8((value >> shift) & 1)) }
        }
        var bytes = Data(repeating: 0, count: (bits.count + 7) / 8)
        for (index, bit) in bits.enumerated() { bytes[index / 8] |= bit << (7 - index % 8) }
        return bytes
    }

    private func keyframe(_ codec: RTPVPXPacketizer<Output>.Codec) -> Data {
        if codec == .vp8 { return Data([0x10, 0, 0, 0x9d, 1, 0x2a, 64, 0, 64, 0]) }
        // Profile 0 keyframe, 8-bit BT.601, 64x64.
        return Data([0x82, 0x49, 0x83, 0x42, 0x20, 0x03, 0xf0, 0x03, 0xf0])
    }

    private func sample(_ bytes: Data, codec: RTPVPXPacketizer<Output>.Codec, time: CMTime, delta: Bool = false) throws -> CMSampleBuffer {
        var description: CMFormatDescription?
        #expect(CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: codec.codecType, width: 64, height: 64, extensions: nil, formatDescriptionOut: &description) == noErr)
        let block = try #require(bytes.makeBlockBuffer())
        var size = bytes.count
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        #expect(CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: description, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr)
        let value = try #require(sample)
        value.isNotSync = delta
        return value
    }

    private func image(value: UInt8) throws -> CVPixelBuffer {
        var pixel: CVPixelBuffer?
        #expect(CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_420YpCbCr8Planar, nil, &pixel) == kCVReturnSuccess)
        let image = try #require(pixel)
        CVPixelBufferLockBaseAddress(image, [])
        defer { CVPixelBufferUnlockBaseAddress(image, []) }
        for plane in 0..<3 {
            let address = try #require(image.baseAddress(ofPlane: plane))
            memset(address, plane == 0 ? Int32(value) : 128, image.bytesPerRow(ofPlane: plane) * image.height(ofPlane: plane))
        }
        return image
    }
}
