import AVFoundation
import Foundation
import Testing
import HaishinKit

@testable import RTCHaishinKit

@Suite struct RTPH264PacketizerTests {
    final class Output: RTPPacketizerDelegate {
        var video: [CMSampleBuffer] = []
        func packetizer(_ packetizer: some RTPPacketizer, didOutput buffer: CMSampleBuffer) { video.append(buffer) }
        func packetizer(_ packetizer: some RTPPacketizer, didOutput buffer: AVAudioCompressedBuffer, when: AVAudioTime) {}
    }

    // A 64 × 64 red Baseline H.264 frame, with SPS/PPS aggregated as a server sends them.
    private let units = ["Z0LACtkEJsBEAAADAAQAAAMAejxImSA=", "aMuDyyA=", "ZYiEBLxGKAAKi8cAASjY4AAvrScnJ1111111111114A="]

    @Test func parameterSetOnlyAggregationWaitsForVideo() throws {
        let output = Output()
        let decoder = RTPH264Packetizer<Output>(ssrc: 1, payloadType: 98)
        decoder.delegate = output
        var parameters = Data([24])
        for value in units.prefix(2) {
            let nal = try #require(Data(base64Encoded: value))
            parameters.append(UInt8(nal.count >> 8))
            parameters.append(UInt8(nal.count & 255))
            parameters.append(nal)
        }
        decoder.append(.init(version: 2, padding: false, extension: false, cc: 0, marker: true, payloadType: 98,
                             sequenceNumber: 40000, timestamp: 90000, ssrc: 1, payload: parameters))
        #expect(output.video.isEmpty)
        decoder.append(.init(version: 2, padding: false, extension: false, cc: 0, marker: true, payloadType: 98,
                             sequenceNumber: 40001, timestamp: 90000, ssrc: 1, payload: try #require(Data(base64Encoded: units[2]))))
        #expect(output.video.count == 1)
    }

    @Test func headerOnlyFUABoundariesPreserveTheNAL() throws {
        let output = Output()
        let decoder = RTPH264Packetizer<Output>(ssrc: 1, payloadType: 98)
        decoder.delegate = output
        var sequence: UInt16 = 30000
        for value in units.prefix(2) {
            decoder.append(.init(version: 2, padding: false, extension: false, cc: 0, marker: false, payloadType: 98,
                                 sequenceNumber: sequence, timestamp: 90000, ssrc: 1, payload: try #require(Data(base64Encoded: value))))
            sequence &+= 1
        }
        let idr = try #require(Data(base64Encoded: units[2]))
        let chunks = [Data([0x7c, 0x85]), Data([0x7c, 0x05]) + idr.dropFirst(), Data([0x7c, 0x45])]
        for (index, chunk) in chunks.enumerated() {
            decoder.append(.init(version: 2, padding: false, extension: false, cc: 0, marker: index == chunks.count - 1, payloadType: 98,
                                 sequenceNumber: sequence, timestamp: 90000, ssrc: 1, payload: chunk))
            sequence &+= 1
        }
        #expect(output.video.count == 1)
    }

    @Test func decodesAggregatedParameterSetsAndIDR() throws {
        let output = Output()
        let decoder = RTPH264Packetizer<Output>(ssrc: 1, payloadType: 98)
        decoder.delegate = output
        var payload = Data([24])
        for value in units {
            let nal = try #require(Data(base64Encoded: value))
            payload.append(UInt8(nal.count >> 8))
            payload.append(UInt8(nal.count & 255))
            payload.append(nal)
        }
        decoder.append(
            .init(
                version: 2, padding: false, extension: false, cc: 0, marker: true, payloadType: 98,
                sequenceNumber: 40000, timestamp: 90000, ssrc: 1, payload: payload))
        let sample = try #require(output.video.first)
        #expect(output.video.count == 1)
        #expect(sample.presentationTimeStamp == CMTime(value: 90000, timescale: 90000))
        #expect(CMVideoFormatDescriptionGetDimensions(try #require(sample.formatDescription)).width == 64)
    }

    @Test func fragmentedFramesPreserveEachTimestamp() throws {
        let output = Output()
        let decoder = RTPH264Packetizer<Output>(ssrc: 1, payloadType: 98)
        decoder.delegate = output
        var sequence: UInt16 = 30000
        for value in units.prefix(2) {
            decoder.append(
                .init(
                    version: 2, padding: false, extension: false, cc: 0, marker: false, payloadType: 98,
                    sequenceNumber: sequence, timestamp: 90000, ssrc: 1, payload: try #require(Data(base64Encoded: value))))
            sequence &+= 1
        }
        let idr = try #require(Data(base64Encoded: units[2]))
        for timestamp: UInt32 in [90000, 96000] {
            let chunks = [Data([0x7c, 0x85]) + idr[1..<12], Data([0x7c, 0x45]) + idr[12...]]
            for (index, chunk) in chunks.enumerated() {
                decoder.append(
                    .init(
                        version: 2, padding: false, extension: false, cc: 0, marker: index == chunks.count - 1, payloadType: 98,
                        sequenceNumber: sequence, timestamp: timestamp, ssrc: 1, payload: chunk))
                sequence &+= 1
            }
        }
        #expect(output.video.map(\.presentationTimeStamp) == [CMTime(value: 90000, timescale: 90000), CMTime(value: 96000, timescale: 90000)])
    }
}

extension RTPH264PacketizerTests {
    @Test func packetizedVideoCrossesTheCounterWrapWithoutChangingEpoch() throws {
        let output = Output()
        let decoder = RTPH264Packetizer<Output>(ssrc: 1, payloadType: 98)
        decoder.delegate = output
        for (index, time) in [UInt32.max - 2999, 0, 6000, 3000].enumerated() {
            decoder.append(try completePacket(sequence: UInt16(40000 + index), time: time, source: 1), now: 0)
        }
        let modulus = Int64(1) << 32
        #expect(output.video.map { $0.presentationTimeStamp.value } == [modulus - 3000, modulus, modulus + 6000, modulus + 3000])
        let epochs = output.video.compactMap { VideoPlaybackTimeline.source(of: $0) }
        #expect(epochs.count == 4)
        #expect(Set(epochs).count == 1)
    }

    @Test func replacementSourceAndConfirmedSequenceRestartGetNewEpochs() throws {
        let output = Output()
        let decoder = RTPH264Packetizer<Output>(ssrc: 1, payloadType: 98)
        decoder.delegate = output
        decoder.append(try completePacket(sequence: 40000, time: 54_000_000, source: 1), now: 0)
        decoder.append(try completePacket(sequence: 1000, time: 9000, source: 2), now: 0.5)
        #expect(output.video.count == 1) // Do not mix an active second source.
        decoder.append(try completePacket(sequence: 40000, time: 9000, source: 2), now: 2)
        #expect(output.video.count == 2)
        let firstEpoch = try #require(VideoPlaybackTimeline.source(of: output.video[0]))
        let replacement = try #require(VideoPlaybackTimeline.source(of: output.video[1]))
        #expect(replacement > firstEpoch)
        for index in 0..<4 {
            decoder.append(try completePacket(sequence: UInt16(1000 + index), time: UInt32(3000 + index * 3000), source: 2), now: 4 + Double(index) / 100)
        }
        #expect(output.video.count == 6)
        let restarted = try #require(VideoPlaybackTimeline.source(of: output.video[2]))
        #expect(restarted > replacement)
        #expect(output.video[2].presentationTimeStamp.value == 3000)
    }

    private func completePacket(sequence: UInt16, time: UInt32, source: UInt32) throws -> RTPPacket {
        var payload = Data([24])
        for value in units {
            let nal = try #require(Data(base64Encoded: value))
            payload.append(UInt8(nal.count >> 8)); payload.append(UInt8(nal.count & 255)); payload.append(nal)
        }
        return RTPPacket(version: 2, padding: false, extension: false, cc: 0, marker: true, payloadType: 98,
            sequenceNumber: sequence, timestamp: time, ssrc: source, payload: payload)
    }
}
