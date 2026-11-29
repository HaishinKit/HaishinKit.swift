import AVFoundation
import Testing
import VPXHaishinKit
@testable import HaishinKit
@testable import RTMPHaishinKit

@Suite struct RTMPVPXTests {
    @Test(arguments: VPXVideoCodecSettings.Format.allCases, [false, true])
    func packetsRoundTrip(format: VPXVideoCodecSettings.Format, framesX: Bool) throws {
        let encoder = try VPXVideoEncoder(settings: .init(videoSize: .init(width: 64, height: 48), format: format))
        let decoder = try VPXVideoDecoder(format: format)
        defer { encoder.invalidate(); decoder.invalidate() }
        var packets: [CMSampleBuffer] = []
        for index in 0..<5 { packets += try encoder.encode(frame(index)) }
        packets += try encoder.finish()
        #expect(packets.count == 5)
        let first = try #require(packets.first)
        let sequence = try #require(RTMPVideoMessage(streamId: 1, timestamp: 0, formatDescription: first.formatDescription))
        let fourCC = try #require(RTMPVideoFourCC(rawValue: format.codecType))
        #expect(sequence.videoFourCC == fourCC)
        let record = try #require(VPDecoderConfigurationRecord(data: Data(sequence.payload.dropFirst(5))))
        var receivedFormat: CMVideoFormatDescription?
        var decoded = 0
        for packet in packets {
            var coded = try #require(RTMPVideoMessage(streamId: 1, timestamp: 0, sampleBuffer: packet))
            if framesX { coded.payload[0] = (coded.payload[0] & 0xF0) | RTMPVideoPacketType.codedFramesX.rawValue }
            #expect(coded.isSupported)
            #expect(coded.videoFourCC == fourCC)
            #expect(coded.compositionTime == 0)
            #expect(coded.payload.count == packet.totalSampleSize + 5)
            #expect(try Data(coded.payload.dropFirst(5)) == packet.dataBuffer?.dataBytes())
            if !packet.isNotSync {
                receivedFormat = record.makeFormatDescription(codec: fourCC, inBand: Data(coded.payload.dropFirst(5)))
            }
            let description = try #require(receivedFormat)
            #expect(CMVideoFormatDescriptionGetDimensions(description).width == 64)
            #expect(CMVideoFormatDescriptionGetDimensions(description).height == 48)
            let received = try #require(coded.makeSampleBuffer(packet.presentationTimeStamp, formatDesciption: description))
            #expect(received.isNotSync == packet.isNotSync)
            let images = try decoder.decode(received)
            decoded += images.count
            #expect(images.first?.presentationTimeStamp == packet.presentationTimeStamp)
        }
        #expect(decoded == 5)
        #expect(packets.contains { $0.isNotSync })
    }

    @Test func rejectsMalformedRecordsAndHeaders() throws {
        let valid = Data([1, 0, 0, 0, 0, 0, 0x82, 2, 2, 2, 0, 0])
        for size in 0..<12 { #expect(VPDecoderConfigurationRecord(data: Data(valid.prefix(size))) == nil) }
        for (index, value): (Int, UInt8) in [(0, 2), (3, 1), (4, 2), (5, 99), (6, 0xA2), (6, 0x88), (8, 16), (8, 18), (10, 1), (11, 1)] {
            var data = valid; data[index] = value
            #expect(VPDecoderConfigurationRecord(data: data) == nil)
        }
        for transfer: UInt8 in [1, 2, 6, 13] {
            var sdr = valid; sdr[8] = transfer
            #expect(VPDecoderConfigurationRecord(data: sdr) != nil)
        }
        let record = try #require(VPDecoderConfigurationRecord(data: valid))
        for codec: RTMPVideoFourCC in [.vp8, .vp9] {
            for size in 0..<10 { #expect(record.makeFormatDescription(codec: codec, inBand: Data(repeating: 0, count: size)) == nil) }
        }
    }

    @Test(arguments: VPXVideoCodecSettings.Format.allCases)
    func fullRangePlaybackIsCodecSpecific(format: VPXVideoCodecSettings.Format) throws {
        let encoder = try VPXVideoEncoder(settings: .init(videoSize: .init(width: 64, height: 48), format: format))
        defer { encoder.invalidate() }
        let first = try #require(encoder.encode(frame(0)).first)
        var sequence = try #require(RTMPVideoMessage(streamId: 0, timestamp: 0, formatDescription: first.formatDescription))
        sequence.payload[5 + 6] |= 1 // Container full-range flag.
        let record = try #require(VPDecoderConfigurationRecord(data: Data(sequence.payload.dropFirst(5))))
        var publishingFormat: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(allocator: nil, codecType: format.codecType,
            width: 64, height: 48,
            extensions: [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: ["vpcC": record.data]] as CFDictionary,
            formatDescriptionOut: &publishingFormat)
        #expect(status == noErr)
        // Publishing is unchanged; the unsupported case is VP8 playback only.
        #expect(RTMPVideoMessage(streamId: 0, timestamp: 0, formatDescription: publishingFormat) != nil)
        var coded = try #require(RTMPVideoMessage(streamId: 0, timestamp: 0, sampleBuffer: first))
        let codec = try #require(RTMPVideoFourCC(rawValue: format.codecType))
        if format == .vp8 {
            #expect(record.makeFormatDescription(codec: codec, inBand: Data(coded.payload.dropFirst(5))) == nil)
        } else {
            // Profile-0 VP9 stores color_range at bit 35, following sync code and color_space.
            coded.payload[5 + 4] |= 0x10
            let description = try #require(record.makeFormatDescription(codec: codec, inBand: Data(coded.payload.dropFirst(5))))
            let sample = try #require(coded.makeSampleBuffer(.zero, formatDesciption: description))
            let decoder = try VPXVideoDecoder(format: format)
            defer { decoder.invalidate() }
            let image = try #require(decoder.decode(sample).first?.imageBuffer)
            #expect(CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        }
    }

    @Test(arguments: VPXVideoCodecSettings.Format.allCases)
    func registeredStreamPublishes(format: VPXVideoCodecSettings.Format) async throws {
        let encoder = try VPXVideoEncoder(settings: .init(videoSize: CGSize(width: 64, height: 48), format: format))
        defer { encoder.invalidate() }
        let first = try #require(encoder.encode(frame(0)).first)
        try await RTMPVPXFactoryRegistration.ready.value
        #expect(RTMPConnection.supportedFourCcList.contains(format.codecType == VideoCodecType.vp8.rawValue ? "vp08" : "vp09"))
        let advertised = RTMPConnection.supportedVideoFourCcInfoMap[format.codecType == VideoCodecType.vp8.rawValue ? "vp08" : "vp09"] as? Int ?? 0
        #expect(advertised & 2 != 0)
        let connection = RTMPConnection()
        let stream = RTMPStream(connection: connection)
        let codec = VideoCodecType(rawValue: format.codecType)
        do {
            try await stream.setVideoSettings(.init(videoSize: .init(width: 64, height: 48), bitRate: 1_000_000, expectedFrameRate: 30, codec: codec))
            await stream.append(try frame(0)) // Establish input metadata before publish; no encoder is running yet.
        }
        await #expect {
            try await stream.setVideoSettings(.init(codec: VideoCodecType(rawValue: 0)))
        } throws: { error in
            if case RTMPStream.Error.unsupportedCodec = error { return true }
            return false
        }
        await #expect(throws: VideoCodecError.notRegistered) {
            try await stream.setVideoSettings(.init(codec: codec, codecFactoryIdentifier: "missing"))
        }
        let publishing = Task {
            try await stream.publish("vpx", metadata: { generated in
                #expect(generated["videocodecid"] as? Int == Int(format.codecType))
                return nil
            })
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while await stream.readyState != .publish && ContinuousClock.now < deadline { await Task.yield() }
        try #require(await stream.readyState == .publish)
        await stream.dispatch(status("NetStream.Publish.Start"), type: .zero)
        _ = try await publishing.value
        let publishCommand = RTMPCommandMessage(streamId: 0, transactionId: 0, objectEncoding: .amf0,
            commandName: "publish", commandObject: nil, arguments: ["vpx", "live"])
        let before = publishCommand.payload.count + status("NetStream.Publish.Start").payload.count
        while await stream.info.byteCount < before && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(await stream.info.byteCount == before)
        let validAtom = Data([1, 0, 0, 0, 0, 0, 0x82, 2, 2, 2, 0, 0])
        let invalidInputs: [(Data?, CFString?)] = [
            (nil, nil), (Data([1, 0, 0, 0, 0]), nil),
            (Data([1, 0, 0, 0, 0, 0, 0x82, 2, 16, 2, 0, 0]), nil),
            (Data([1, 0, 0, 0, 0, 0, 0x82, 2, 18, 2, 0, 0]), nil),
            (validAtom, kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG),
            (validAtom, kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ)
        ]
        for (atom, transfer) in invalidInputs {
            var invalidFormat: CMVideoFormatDescription?
            var extensions: [CFString: Any] = [:]
            if let atom { extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] = ["vpcC": atom] }
            if let transfer { extensions[kCMFormatDescriptionExtension_TransferFunction] = transfer }
            let formatStatus = CMVideoFormatDescriptionCreate(allocator: nil, codecType: format.codecType,
                width: 64, height: 48, extensions: extensions as CFDictionary, formatDescriptionOut: &invalidFormat)
            #expect(formatStatus == noErr)
            var timing = CMSampleTimingInfo(duration: .init(value: 1, timescale: 30),
                presentationTimeStamp: .init(value: 10, timescale: 30), decodeTimeStamp: .invalid)
            var size = first.totalSampleSize
            var invalidSample: CMSampleBuffer?
            let status = CMSampleBufferCreateReady(allocator: nil, dataBuffer: first.dataBuffer,
                formatDescription: try #require(invalidFormat), sampleCount: 1, sampleTimingEntryCount: 1,
                sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &invalidSample)
            #expect(status == noErr)
            let invalid = try #require(invalidSample)
            #expect(RTMPVideoMessage(streamId: 0, timestamp: 0, formatDescription: invalidFormat) == nil)
            #expect(RTMPVideoMessage(streamId: 0, timestamp: 0, sampleBuffer: invalid) == nil)
            await stream.append(invalid)
            #expect(await stream.info.byteCount == before)
        }
        await stream.append(try frame(0))
        let configuration = try #require(RTMPVideoMessage(streamId: 0, timestamp: 0, formatDescription: first.formatDescription))
        let coded = try #require(RTMPVideoMessage(streamId: 0, timestamp: 0, sampleBuffer: first))
        let expected = before + configuration.payload.count + coded.payload.count
        let outputDeadline = ContinuousClock.now.advanced(by: .seconds(30))
        while await stream.info.byteCount < expected && ContinuousClock.now < outputDeadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await stream.info.byteCount == expected)
        let closing = Task { try await stream.close() }
        while await stream.readyState != .idle && ContinuousClock.now < outputDeadline { await Task.yield() }
        await stream.dispatch(status("NetStream.Unpublish.Success"), type: .zero)
        _ = try await closing.value
    }

    @Test(arguments: VPXVideoCodecSettings.Format.allCases)
    func registeredStreamPlays(format: VPXVideoCodecSettings.Format) async throws {
        try await RTMPVPXFactoryRegistration.ready.value
        let encoder = try VPXVideoEncoder(settings: .init(videoSize: .init(width: 64, height: 48), format: format))
        defer { encoder.invalidate() }
        var packets: [CMSampleBuffer] = []
        for index in 0..<5 { packets += try encoder.encode(frame(index)) }
        let first = try #require(packets.first)
        let stream = RTMPStream(connection: RTMPConnection())
        let output = RTMPVPXTestOutput()
        await stream.addOutput(output)
        let playing = Task { try await stream.play("vpx") }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while await stream.readyState != .play && ContinuousClock.now < deadline { await Task.yield() }
        try #require(await stream.readyState == .play)
        await stream.dispatch(status("NetStream.Play.Start"), type: .zero)
        _ = try await playing.value
        var sequence = try #require(RTMPVideoMessage(streamId: 0, timestamp: 0, formatDescription: first.formatDescription))
        sequence.payload[5 + 7] = 1
        sequence.payload[5 + 8] = 1
        sequence.payload[5 + 9] = 1
        for transfer: UInt8 in [16, 18] {
            var hdrSequence = sequence
            hdrSequence.payload[5 + 8] = transfer
            #expect(VPDecoderConfigurationRecord(data: Data(hdrSequence.payload.dropFirst(5))) == nil)
            await stream.dispatch(hdrSequence, type: .zero)
            let hdrFrame = try #require(RTMPVideoMessage(streamId: 0, timestamp: 0, sampleBuffer: first))
            await stream.dispatch(hdrFrame, type: .one)
        }
        await stream.dispatch(sequence, type: .zero)
        for packet in packets {
            let message = try #require(RTMPVideoMessage(streamId: 0, timestamp: 33, sampleBuffer: packet))
            await stream.dispatch(message, type: .one)
        }
        while output.count == 0 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(output.count > 0)
        #expect(output.colors == ["ITU_R_709_2", "ITU_R_709_2", "ITU_R_709_2"])
        let closing = Task { try await stream.close() }
        while await stream.readyState != .idle && ContinuousClock.now < deadline { await Task.yield() }
        await stream.dispatch(status("NetStream.Play.Stop"), type: .zero)
        _ = try await closing.value
    }

    private func status(_ code: String) -> RTMPCommandMessage {
        RTMPCommandMessage(streamId: 0, transactionId: 0, objectEncoding: .amf0,
            commandName: "onStatus", commandObject: nil, arguments: [["level": "status", "code": code] as AMFObject])
    }

    private func frame(_ index: Int) throws -> CMSampleBuffer {
        var pixel: CVPixelBuffer?
        #expect(CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_420YpCbCr8Planar, nil, &pixel) == kCVReturnSuccess)
        let image = try #require(pixel)
        CVPixelBufferLockBaseAddress(image, [])
        for plane in 0..<3 {
            let data = try #require(CVPixelBufferGetBaseAddressOfPlane(image, plane))
            memset(data, plane == 0 ? Int32(80 + index) : (plane == 1 ? 96 : 160),
                CVPixelBufferGetBytesPerRowOfPlane(image, plane) * CVPixelBufferGetHeightOfPlane(image, plane))
        }
        CVPixelBufferUnlockBaseAddress(image, [])
        var format: CMVideoFormatDescription?
        #expect(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &format) == noErr)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: CMTime(value: Int64(index), timescale: 30), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        #expect(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: format!, sampleTiming: &timing, sampleBufferOut: &sample) == noErr)
        return try #require(sample)
    }
}
