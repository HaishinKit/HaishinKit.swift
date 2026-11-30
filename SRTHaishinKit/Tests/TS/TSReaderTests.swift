import CoreMedia
import Foundation
import HaishinKit
import Testing

@testable import SRTHaishinKit

@Suite struct TSReaderTests {
    @Test(arguments: [3, 4], [UInt8(0x65), UInt8(0x41)])
    func multipleH264SlicesPreserveOrder(startCodeLength: Int, nalHeader: UInt8) async throws {
        try await expectH264Slices(startCodeLength: startCodeLength, nalHeader: nalHeader, sliceCount: 3)
    }

    @Test(arguments: [3, 4], [UInt8(0x65), UInt8(0x41)])
    func singleH264SliceIsPreserved(startCodeLength: Int, nalHeader: UInt8) async throws {
        try await expectH264Slices(startCodeLength: startCodeLength, nalHeader: nalHeader, sliceCount: 1)
    }

    private func expectH264Slices(startCodeLength: Int, nalHeader: UInt8, sliceCount: Int) async throws {
        let programMapPID: UInt16 = 4096
        let videoPID: UInt16 = 256
        let pat = TSProgramAssociation()
        pat.programs = [1: programMapPID]
        let pmt = TSProgramMap()
        pmt.PCRPID = videoPID
        var video = ESSpecificData()
        video.streamType = .h264
        video.elementaryPID = videoPID
        pmt.elementaryStreamSpecificData = [video]

        let parameterSets = [
            Data([103, 77, 64, 13, 218, 5, 7, 236, 4, 64, 0, 0, 3, 0, 64, 0, 0, 7, 131, 197, 10, 168]),
            Data([104, 239, 60, 128])
        ]
        // Distinct synthetic slices test byte preservation, not video decoding.
        // Multiple slices span TS packets so PES reassembly is exercised too.
        let slices = (1...sliceCount).map { index in
            Data([nalHeader, UInt8(index)]) + Data(repeating: 0x80, count: 94)
        }
        let units = [Data([0x09, 0xf0])] + parameterSets + [Data([0x06, 0x05, 0x80])] + slices
        var annexB = Data()
        for unit in units {
            annexB.append(contentsOf: Array(repeating: 0, count: startCodeLength - 1) + [1])
            annexB.append(unit)
        }

        // Video PES with unspecified length and PTS = 0, flushed by the next PES.
        let header = Data([0, 0, 1, 0xe0, 0, 0, 0x80, 0x80, 5, 0x21, 0, 1, 0, 1])
        let pes = try #require(PacketizedElementaryStream(header + annexB))
        let videoPackets = pes.arrayOfPackets(videoPID, PCR: nil)
        let nextPES = try #require(videoPackets.first)
        let packets = pat.arrayOfPackets(0) + pmt.arrayOfPackets(programMapPID) + videoPackets + [nextPES]
        let transportStream = packets.reduce(into: Data()) { $0.append($1.data) }

        let reader = TSReader()
        var output = reader.output.makeAsyncIterator()
        #expect(reader.read(transportStream) == transportStream.count)
        // Finish the stream before awaiting, so a missing sample fails instead of hanging.
        reader.clear()
        let (pid, sampleBuffer) = try #require(await output.next())
        let blockBuffer = try #require(sampleBuffer.dataBuffer)
        var expected = Data()
        for slice in slices {
            expected.append(contentsOf: [0, 0, 0, UInt8(slice.count)])
            expected.append(slice)
        }
        #expect(pid == videoPID)
        #expect(sampleBuffer.formatDescription?.mediaSubType == .h264)
        #expect(sampleBuffer.numSamples == 1)
        #expect(sampleBuffer.isNotSync == (nalHeader == 0x41))
        #expect(try blockBuffer.dataBytes() == expected)
        #expect(await output.next() == nil)
    }
}

extension TSReaderTests {
    @Test(arguments: [false, true])
    func realPESPacketsDistinguishWrapFromDeclaredDiscontinuity(discontinuity: Bool) async throws {
        let mapPID: UInt16 = 4096, videoPID: UInt16 = 256
        let pat = TSProgramAssociation(); pat.programs = [1: mapPID]
        let pmt = TSProgramMap(); pmt.PCRPID = videoPID
        var video = ESSpecificData(); video.streamType = .h264; video.elementaryPID = videoPID
        pmt.elementaryStreamSpecificData = [video]
        let modulus = Int64(1) << 33
        var packets = pat.arrayOfPackets(0) + pmt.arrayOfPackets(mapPID)
        for (index, time) in [modulus - 100, 100].enumerated() {
            var header = PESOptionalHeader()
            header.ptsDtsIndicator = 2; header.pesHeaderLength = 5
            header.optionalFields = TSTimestamp.encode(time, 0x20)
            var annexB = Data()
            let units = [Data([103, 77, 64, 13, 218, 5, 7, 236, 4, 64, 0, 0, 3, 0, 64, 0, 0, 7, 131, 197, 10, 168]),
                Data([104, 239, 60, 128]), Data([0x65]) + Data(repeating: 0x80, count: 400)]
            for unit in units { annexB.append(contentsOf: [0, 0, 0, 1]); annexB.append(unit) }
            let length = header.data.count + annexB.count
            let bytes = Data([0, 0, 1, 0xe0, UInt8(length >> 8), UInt8(length & 255)]) + header.data + annexB
            let pes = try #require(PacketizedElementaryStream(bytes))
            var group = pes.arrayOfPackets(videoPID, PCR: 0)
            if index == 1 && discontinuity { group[0].adaptationField?.discontinuityIndicator = true }
            packets += group
        }
        let reader = TSReader()
        var iterator = reader.output.makeAsyncIterator()
        let bytes = packets.reduce(into: Data()) { $0.append($1.data) }
        #expect(reader.read(bytes) == bytes.count)
        reader.clear()
        let firstPair = try #require(await iterator.next())
        let secondPair = try #require(await iterator.next())
        let first = firstPair.1, second = secondPair.1
        #expect(first.presentationTimeStamp.value == modulus - 100)
        #expect(second.presentationTimeStamp.value == (discontinuity ? 100 : modulus + 100))
        let firstEpoch = try #require(VideoPlaybackTimeline.source(of: first))
        let secondEpoch = try #require(VideoPlaybackTimeline.source(of: second))
        #expect(discontinuity ? secondEpoch > firstEpoch : secondEpoch == firstEpoch)
        #expect(await iterator.next() == nil)
    }
}
