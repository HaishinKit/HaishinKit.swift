import AVFoundation
import Foundation
import Testing

@testable import RTCHaishinKit

@Suite struct RTPTimestampTests {
    @Test func opusContinuesAcrossSampleClockRestarts() throws {
        let packetizer = RTPOpusPacketizer<RTCTrack>(ssrc: 1, payloadType: 111)
        let description = try #require(packetizer.makeFormatDescription())
        var streamDescription = try #require(description.audioStreamBasicDescription)
        let format = try #require(AVAudioFormat(streamDescription: &streamDescription))
        let packet = AVAudioCompressedBuffer(format: format, packetCapacity: 1, maximumPacketSize: 1)
        packet.data.storeBytes(of: UInt8(0), as: UInt8.self)
        packet.packetDescriptions?.pointee = .init(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: 1)
        packet.packetCount = 1
        packet.byteLength = 1
        var timestamps: [UInt32] = []
        for position: Int64 in [48_000, 48_960, 0, 960, 2880, 0] {
            packetizer.append(packet, when: AVAudioTime(sampleTime: position, atRate: 48_000)) {
                timestamps.append($0.timestamp)
            }
        }
        #expect(timestamps == [0, 960, 1920, 2880, 4800, 5760])
    }

    @Test func audioHonorsHostZeroAndWrapsAt32Bits() {
        var timestamp = RTPTimestamp(48_000)
        #expect(timestamp.convert(AVAudioTime(hostTime: 0, sampleTime: 48_000, atRate: 48_000), duration: 960) == 0)
        #expect(timestamp.convert(AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: 0.04)), duration: 480) == 1920)
        #expect(timestamp.convert(AVAudioTime(sampleTime: 96_000, atRate: 48_000), duration: 960) == 2400)
        timestamp.reset()
        let wrap = Int64(UInt32.max) + 1
        #expect(timestamp.convert(AVAudioTime(sampleTime: 0, atRate: 48_000), duration: 960) == 0)
        #expect(timestamp.convert(AVAudioTime(sampleTime: wrap - 480, atRate: 48_000), duration: 960) == UInt32.max - 479)
        #expect(timestamp.convert(AVAudioTime(sampleTime: wrap + 480, atRate: 48_000), duration: 960) == 480)
    }

    @Test func convertRTPPacketTimestamp_H264() throws {
        var timestamp = RTPTimestamp(90000.0)
        #expect(timestamp.convert(CMTime(value: 511364443358833, timescale: 1000000000)) == 0)
        #expect(timestamp.convert(CMTime(value: 511364476594833, timescale: 1000000000)) == 2991)
        #expect(timestamp.convert(CMTime(value: 511364509930833, timescale: 1000000000)) == 5991)
    }

    @Test func onlyANewSendRunRebasesAnOverlappingVideoClock() {
        var clock = RTPTimestamp(90_000)
        let first = UUID()
        let second = UUID()
        for (frame, expected) in zip([0, 2, 1, 0], [0, 6000, 3000, 0]) {
            #expect(clock.convert(CMTime(value: Int64(frame), timescale: 30), runID: first) == UInt32(expected))
        }
        #expect(clock.convert(.zero, runID: second) == 6001)
        #expect(clock.convert(CMTime(value: 1, timescale: 30), runID: second) == 9001)
        #expect(clock.convert(CMTime(value: 3, timescale: 30), runID: UUID()) == 15001)
    }

    @Test func videoRetainsItsTimelineAcrossWrapAndInvalidTimes() {
        var timestamp = RTPTimestamp(90_000)
        #expect(timestamp.convert(CMTime.invalid) == nil)
        #expect(timestamp.convert(CMTime(value: 1, timescale: 1)) == 0)
        #expect(timestamp.convert(CMTime(value: 50_001, timescale: 1)) == UInt32(truncatingIfNeeded: 4_500_000_000))
        #expect(timestamp.convert(CMTime.indefinite) == nil)
        #expect(timestamp.convert(CMTime.zero) == UInt32(truncatingIfNeeded: 4_500_000_001))
        #expect(timestamp.convert(CMTime(value: 2, timescale: 100_000)) == UInt32(truncatingIfNeeded: 4_500_000_002))
    }
}
