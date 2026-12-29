import AVFoundation
import Foundation
import Testing

@testable import RTCHaishinKit

@Suite struct RTPH264PacketizerTests {
    final class Output: RTPPacketizerDelegate {
        var video: [CMSampleBuffer] = []
        func packetizer(_ packetizer: some RTPPacketizer, didOutput buffer: CMSampleBuffer) { video.append(buffer) }
        func packetizer(_ packetizer: some RTPPacketizer, didOutput buffer: AVAudioCompressedBuffer, when: AVAudioTime) {}
    }

    // A 64 × 64 red Baseline H.264 frame, with SPS/PPS aggregated as a server sends them.
    private let units = ["Z0LACtkEJsBEAAADAAQAAAMAejxImSA=", "aMuDyyA=", "ZYiEBLxGKAAKi8cAASjY4AAvrScnJ1111111111114A="]

    @Test func sendingAfterRestartUsesOneTimestampForAllNALsAndFragments() throws {
        let output = Output()
        let decoder = RTPH264Packetizer<Output>(ssrc: 1, payloadType: 98)
        decoder.delegate = output
        for (index, unit) in units.enumerated() {
            var payload = try #require(Data(base64Encoded: unit))
            if index == 2 { payload.append(Data(repeating: 0x55, count: 2400)) }
            decoder.append(.init(version: 2, padding: false, extension: false, cc: 0, marker: index == 2, payloadType: 98,
                                 sequenceNumber: UInt16(index), timestamp: 90000, ssrc: 1, payload: payload))
        }
        let sample = try #require(output.video.first)
        let sender = RTPH264Packetizer<Output>(ssrc: 2, payloadType: 98)
        for (source, expected) in zip([4, 6, 5, 0, 1], [0, 45000, 22500, 45001, 67501]) {
            let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: Int64(source), timescale: 4), decodeTimeStamp: .invalid)
            let frame = try CMSampleBuffer(copying: sample, withNewTiming: [timing])
            var packets: [RTPPacket] = []
            sender.append(frame) { packets.append($0) }
            #expect(packets.count > 3)
            #expect(packets.allSatisfy { $0.timestamp == UInt32(expected) })
        }
    }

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
        #expect(try #require(sample.formatDescription).dimensions.width == 64)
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
