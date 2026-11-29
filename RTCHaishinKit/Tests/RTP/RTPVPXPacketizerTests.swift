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
            #expect(CVPixelBufferGetWidth(pixels) == 64)
            #expect(CVPixelBufferGetHeight(pixels) == 64)
        }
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
        sender.append(try sample(Data([1, 0, 0]), codec: codec, time: CMTime(value: 1, timescale: 30), delta: true)) { receiver.append($0) }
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
            let address = try #require(CVPixelBufferGetBaseAddressOfPlane(image, plane))
            memset(address, plane == 0 ? Int32(value) : 128, CVPixelBufferGetBytesPerRowOfPlane(image, plane) * CVPixelBufferGetHeightOfPlane(image, plane))
        }
        return image
    }
}
