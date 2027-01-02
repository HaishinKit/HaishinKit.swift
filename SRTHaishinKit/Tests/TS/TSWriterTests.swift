import AVFoundation
import CoreMedia
import Foundation
import Testing

@testable import SRTHaishinKit

@Suite struct TSWriterTests {
    @Test func bothTracksCountFromTheFirstVideoFrame() async throws {
        let packets = try await written { writer in
            writer.audioFormat = try audioFormat()
            writer.append(try audio(), when: hostTime(9.98))
            let first = try video(at: 10)
            writer.videoFormat = first.formatDescription
            writer.append(first)
            writer.append(try audio(), when: hostTime(9.99))
            writer.append(try audio(), when: hostTime(10.02))
        }
        let video = pts(packets, TSWriter.defaultVideoPID)
        #expect(video.count == 1)
        #expect(abs((video.first ?? 0) - 9000) <= 1)
        let audio = pts(packets, TSWriter.defaultAudioPID)
        #expect(audio.count == 1)
        #expect(abs((audio.first ?? 0) - 10800) <= 1)
    }

    private func written(_ body: (TSWriter) throws -> Void) async throws -> [TSPacket] {
        let writer = TSWriter()
        writer.expectedMedias = [.audio, .video]
        let output = writer.output
        try body(writer)
        writer.clear()
        var data = Data()
        for await chunk in output { data.append(chunk) }
        return stride(from: 0, to: data.count, by: TSPacket.size).compactMap { TSPacket(data: data.subdata(in: $0..<$0 + TSPacket.size)) }
    }

    private func pts(_ packets: [TSPacket], _ pid: UInt16) -> [Int64] {
        packets.filter { $0.pid == pid && $0.payloadUnitStartIndicator }.compactMap {
            PacketizedElementaryStream($0.payload)?.optionalPESHeader.map { TSTimestamp.decode($0.optionalFields, offset: 0) }
        }
    }

    private func hostTime(_ seconds: Double) -> AVAudioTime {
        AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: seconds))
    }

    private func audioFormat() throws -> AVAudioFormat {
        try #require(AVAudioFormat(settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1]))
    }

    private func audio() throws -> AVAudioCompressedBuffer {
        let buffer = AVAudioCompressedBuffer(format: try audioFormat(), packetCapacity: 1, maximumPacketSize: 1024)
        buffer.packetCount = 1
        buffer.byteLength = 16
        return buffer
    }

    private func video(at seconds: Double) throws -> CMSampleBuffer {
        var format: CMFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_H264, width: 640, height: 360, extensions: nil, formatDescriptionOut: &format)
        var block: CMBlockBuffer?
        let nal = Data([0, 0, 0, 2, 0x65, 0x88])
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: nal.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: nal.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        nal.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: nal.count) }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(seconds: seconds, preferredTimescale: 90000), decodeTimeStamp: .invalid)
        var length = nal.count
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &length, sampleBufferOut: &sample)
        return try #require(sample)
    }
}
