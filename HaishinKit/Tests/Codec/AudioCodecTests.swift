import AVFoundation
import Foundation
import Testing

@testable import HaishinKit

@Suite struct AudioCodecTests {
    // Each test drives the codec and inspects its synchronous callbacks on the same thread.
    private final class Output: AudioCodecDelegate, @unchecked Sendable {
        private(set) var frames: [(buffer: AVAudioBuffer, when: AVAudioTime)] = []
        var onFirst: (() -> Void)?

        func audioCodec(didOutput buffer: AVAudioBuffer, when: AVAudioTime) {
            frames.append((buffer, when))
            if frames.count == 1 { onFirst?() }
        }
    }

    @Test func opusDecoderDeliversEachShortPacketOnce() throws {
        let encoder = HaishinKit.AudioCodec()
        let encoded = Output()
        encoder.settings.format = .opus
        encoder.delegate = encoded
        encoder.startRunning()
        defer { encoder.stopRunning() }
        let source = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000, numSamples: 960, channels: 2))
        for index in 0..<8 {
            encoder.append(source, when: AVAudioTime(sampleTime: Int64(index * 960), atRate: 48_000))
        }
        try #require(encoded.frames.count >= 4)
        let decoder = HaishinKit.AudioCodec()
        let decoded = Output()
        decoder.settings.format = .pcm
        decoder.delegate = decoded
        decoder.startRunning()
        defer { decoder.stopRunning() }
        let expected = (0..<4).map { CMTime(value: Int64(48_000 + $0 * 960), timescale: 48_000) }
        for (frame, time) in zip(encoded.frames, expected) {
            decoder.append(frame.buffer, when: time.makeAudioTime())
        }

        #expect(decoded.frames.map { $0.when.makeTime() } == expected)
        #expect(Set(decoded.frames.map { ObjectIdentifier($0.buffer) }).count == expected.count)
        for (index, frame) in decoded.frames.enumerated() {
            let pcm = try #require(frame.buffer as? AVAudioPCMBuffer)
            // The decoder can trim priming frames from the first packet.
            #expect(index == 0 ? (1...960).contains(pcm.frameLength) : pcm.frameLength == 960)
            let samples = try #require(pcm.floatChannelData?[0])
            #expect(UnsafeBufferPointer(start: samples, count: Int(pcm.frameLength)).contains { $0 != 0 })
        }
    }

    @Test(arguments: [16_384, 48_000])
    func longPCMProducesTheSameAACTimelineAsSequentialInput(frameCount: Int) throws {
        let source = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000, numSamples: frameCount, channels: 2))
        let samples = try #require(source.int16ChannelData?.pointee)
        func encode(chunkSize: Int) throws -> [AVAudioFramePosition] {
            let encoder = HaishinKit.AudioCodec()
            let output = Output()
            encoder.delegate = output
            encoder.startRunning()
            defer { encoder.stopRunning() }
            let pcm = try #require(AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: AVAudioFrameCount(chunkSize)))
            let destination = try #require(pcm.int16ChannelData?.pointee)
            for offset in stride(from: 0, to: frameCount, by: chunkSize) {
                let count = min(chunkSize, frameCount - offset)
                pcm.frameLength = AVAudioFrameCount(count)
                destination.update(from: samples.advanced(by: offset * 2), count: count * 2)
                encoder.append(pcm, when: AVAudioTime(sampleTime: Int64(48_000 + offset), atRate: 48_000))
            }
            #expect(output.frames.allSatisfy { (($0.buffer as? AVAudioCompressedBuffer)?.byteLength ?? 0) > 0 })
            return output.frames.map { $0.when.sampleTime }
        }

        // The encoder can retain its last frames until more PCM arrives.
        let expected = try encode(chunkSize: 1024)
        let first = try #require(expected.first)
        #expect(first == 48_000 + 1024)
        #expect(try encode(chunkSize: frameCount) == expected)
    }

    @Test func switchingResampledDevicesUsesTheContinuousHostClock() throws {
        let mixer = AudioMixerBySingleTrack()
        let mixed = AudioMixerBySingleTrackTests.Result()
        mixer.delegate = mixed
        mixer.settings = .init(sampleRate: 48_000)
        let first = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000))
        let second = try #require(AVAudioPCMBufferFactory.makeSinWave(16_000, numSamples: 4096))
        // The two devices have the same frame counter but different rates and origins.
        mixer.append(0, buffer: first, when: .init(hostTime: AVAudioTime.hostTime(forSeconds: 100), sampleTime: 480_000, atRate: 48_000))
        mixer.settings.mainTrack = 1
        let next = AVAudioTime.hostTime(forSeconds: 100 + 1024.0 / 48_000)
        mixer.append(1, buffer: second, when: .init(hostTime: next, sampleTime: 480_000, atRate: 16_000))
        try #require(mixed.times.count > 2)
        #expect(mixed.times[1].sampleTime == 1_440_000)

        func encode(useDeviceClocks: Bool) -> [AVAudioFramePosition] {
            let encoder = HaishinKit.AudioCodec()
            let output = Output()
            encoder.delegate = output
            encoder.startRunning()
            defer { encoder.stopRunning() }
            for (pcm, time) in zip(mixed.outputs, mixed.times) {
                encoder.append(pcm, when: useDeviceClocks ? time : AVAudioTime(hostTime: time.hostTime))
            }
            return output.frames.map { $0.when.sampleTime }
        }
        let expected = encode(useDeviceClocks: false)
        try #require(!expected.isEmpty)
        let actual = encode(useDeviceClocks: true)
        try #require(actual.count == expected.count)
        #expect(actual == expected)
    }

    @Test func deliversOwnedAACPacketsSynchronouslyWithAdvancedTimestamps() throws {
        let encoder = HaishinKit.AudioCodec()
        let output = Output()
        encoder.delegate = output
        encoder.startRunning()
        let input = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000, numSamples: 8192))
        encoder.append(input, when: AVAudioTime(hostTime: 0, sampleTime: 0, atRate: 48_000))
        try #require(output.frames.count > 1)
        let first = try #require(output.frames.first?.buffer as? AVAudioCompressedBuffer)
        let bytes = Data(bytes: first.data, count: Int(first.byteLength))
        #expect(!bytes.isEmpty)
        encoder.append(input, when: AVAudioTime(sampleTime: 8192, atRate: 48_000))
        encoder.stopRunning()
        #expect(Data(bytes: first.data, count: Int(first.byteLength)) == bytes)
        #expect(Set(output.frames.map { ObjectIdentifier($0.buffer) }).count == output.frames.count)
        for (index, frame) in output.frames.enumerated() {
            #expect(frame.when.sampleTime == Int64(index + 1) * 1024)
            #expect(frame.when.sampleRate == 48_000)
        }
    }

    @Test(arguments: [true, false])
    func delegateCanStopOrReconfigureDuringConversion(stop: Bool) throws {
        let encoder = HaishinKit.AudioCodec()
        var output: Output? = Output()
        output?.onFirst = {
            if stop {
                encoder.stopRunning()
            } else {
                encoder.settings.channelMap = [0, 0]
            }
        }
        encoder.delegate = output
        encoder.startRunning()
        let input = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000, numSamples: 8192))
        encoder.append(input, when: .init())
        #expect(output?.frames.count == 1)
        #expect(encoder.isRunning == !stop)
        encoder.startRunning()
        encoder.append(input, when: .init())
        #expect((output?.frames.count ?? 0) > 1)
        #expect(encoder.outputFormat?.channelCount == (stop ? 1 : 2))
        output = nil
        #expect(encoder.delegate == nil)
        encoder.stopRunning()
    }

    @Test func restartingFromEncoderCallbackDropsRemainingPCMFromPreviousRun() throws {
        let encoder = HaishinKit.AudioCodec()
        let output = Output()
        output.onFirst = {
            encoder.stopRunning()
            encoder.startRunning()
        }
        encoder.delegate = output
        encoder.startRunning()
        defer { encoder.stopRunning() }
        let input = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000, numSamples: 48_000))
        encoder.append(input, when: AVAudioTime(sampleTime: 0, atRate: 48_000))
        try #require(output.frames.count == 1)
        encoder.append(input, when: AVAudioTime(sampleTime: 96_000, atRate: 48_000))
        try #require(output.frames.count > 1)
        #expect(output.frames[1].when.sampleTime == 96_000 + 1024)
    }

    @Test func restartingFromDecoderCallbackDropsRemainingPacketsFromPreviousRun() throws {
        let encoder = HaishinKit.AudioCodec()
        let encoded = Output()
        encoder.delegate = encoded
        encoder.startRunning()
        let input = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000, numSamples: 8192))
        encoder.append(input, when: .init())
        encoder.stopRunning()
        let packet = try #require(encoded.frames.first?.buffer as? AVAudioCompressedBuffer)
        var data = Data(count: ADTSHeader.size + Int(packet.byteLength))
        packet.encode(to: &data)
        let block = try #require((data + data).makeBlockBuffer())
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1920, timescale: 90_000),
                                        presentationTimeStamp: CMTime(value: 90_000, timescale: 90_000), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        try #require(CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: packet.format.formatDescription,
            sampleCount: 2, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: [data.count], sampleBufferOut: &sample) == noErr)
        let batch = try #require(sample)
        let decoder = HaishinKit.AudioCodec()
        let output = Output()
        output.onFirst = {
            decoder.stopRunning()
            decoder.startRunning()
        }
        decoder.settings.format = .pcm
        decoder.delegate = output
        decoder.startRunning()
        decoder.append(batch)
        #expect(output.frames.count == 1)
        decoder.append(batch)
        #expect(output.frames.count == 3)
        // MPEG-TS runs at 90 kHz, while the decoded AAC packets run at 48 kHz.
        #expect(output.frames.map { $0.when.sampleTime } == [48_000, 48_000, 49_024])
        #expect(output.frames.allSatisfy { $0.when.sampleRate == 48_000 })
        decoder.stopRunning()
    }

    @Test func outgoingAudioStartsANewTimelineAfterRestart() async throws {
        actor Timeline {
            private(set) var samples: [AVAudioFramePosition] = []

            func record(_ sample: StreamSample) {
                if case let .audio(_, when) = sample {
                    samples.append(when.sampleTime)
                }
            }
        }
        let outgoing = OutgoingStream()
        let input = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000, numSamples: 8192))
        let first = Timeline()
        outgoing.startRunning { await first.record($0) }
        outgoing.append(input, when: AVAudioTime(hostTime: 0))
        await outgoing.flush()
        outgoing.stopRunning()

        let second = Timeline()
        outgoing.startRunning { await second.record($0) }
        outgoing.append(input, when: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: 1)))
        await outgoing.flush()
        outgoing.stopRunning()

        let firstTimes = await first.samples
        let secondTimes = await second.samples
        let firstStart = try #require(firstTimes.first)
        let secondStart = try #require(secondTimes.first)
        #expect(firstStart == 1024)
        #expect(secondStart == 48_000 + 1024)
        #expect(firstTimes.allSatisfy { $0 < 48_000 })
        #expect(secondTimes.allSatisfy { $0 >= 48_000 })
    }

    @Test func aac_44100hz_step_1024() {
        let encoder = HaishinKit.AudioCodec()
        encoder.startRunning()
        for _ in 0..<10 {
            if let sampleBuffer = AVAudioPCMBufferFactory.makeSinWave(44100, numSamples: 1024) {
                encoder.append(sampleBuffer, when: .init())
            }
        }
        #expect(encoder.outputFormat?.sampleRate == 44100)
    }

    @Test func aac_48000hz_step_1024() {
        let encoder = HaishinKit.AudioCodec()
        encoder.startRunning()
        for _ in 0..<10 {
            if let sampleBuffer = AVAudioPCMBufferFactory.makeSinWave(48000.0, numSamples: 1024) {
                encoder.append(sampleBuffer, when: .init())
            }
        }
        #expect(encoder.outputFormat?.sampleRate == 48000)
    }

    @Test func aac_24000hz_step_1024() {
        let encoder = HaishinKit.AudioCodec()
        encoder.startRunning()
        for _ in 0..<10 {
            if let sampleBuffer = AVAudioPCMBufferFactory.makeSinWave(24000.0, numSamples: 1024) {
                encoder.append(sampleBuffer, when: .init())
            }
        }
        #expect(encoder.outputFormat?.sampleRate == 24000)
    }

    @Test func aac_16000hz_step_1024() {
        let encoder = HaishinKit.AudioCodec()
        encoder.startRunning()
        for _ in 0..<10 {
            if let sampleBuffer = AVAudioPCMBufferFactory.makeSinWave(16000.0, numSamples: 1024) {
                encoder.append(sampleBuffer, when: .init())
            }
        }
        #expect(encoder.outputFormat?.sampleRate == 16000)
    }

    @Test func aac_8000hz_step_256() {
        let encoder = HaishinKit.AudioCodec()
        encoder.startRunning()
        for _ in 0..<10 {
            if let sampleBuffer = AVAudioPCMBufferFactory.makeSinWave(8000.0, numSamples: 256) {
                encoder.append(sampleBuffer, when: .init())
            }
        }
        #expect(encoder.outputFormat?.sampleRate == 8000)
    }

    @Test func aac_8000hz_step_960() {
        let encoder = HaishinKit.AudioCodec()
        encoder.startRunning()
        for _ in 0..<10 {
            if let sampleBuffer = AVAudioPCMBufferFactory.makeSinWave(8000.0, numSamples: 960) {
                encoder.append(sampleBuffer, when: .init())
            }
        }
        #expect(encoder.outputFormat?.sampleRate == 8000)
    }

    @Test func aac_44100hz_step_1224() {
        let encoder = HaishinKit.AudioCodec()
        encoder.startRunning()
        for _ in 0..<10 {
            if let sampleBuffer = AVAudioPCMBufferFactory.makeSinWave(44100.0, numSamples: 1224) {
                encoder.append(sampleBuffer, when: .init())
            }
        }
    }

    @Test func aac_1_channel_to_2_channel() {
        let encoder = HaishinKit.AudioCodec()
        encoder.settings = .init(downmix: false, channelMap: [0, 0])
        encoder.startRunning()
        for _ in 0..<10 {
            if let sampleBuffer = AVAudioPCMBufferFactory.makeSinWave(44100.0, numSamples: 1024) {
                encoder.append(sampleBuffer, when: .init())
            }
        }
        #expect(encoder.outputFormat?.channelCount == 2)
    }

    @Test func aac_44100_any_steps() {
        let numSamples: [Int] = [1024, 1024, 1028, 1024, 1028, 1028, 962, 962, 960, 2237, 2236]
        let encoder = HaishinKit.AudioCodec()
        encoder.startRunning()
        for numSample in numSamples {
            if let sampleBuffer = AVAudioPCMBufferFactory.makeSinWave(44100.0, numSamples: numSample) {
                encoder.append(sampleBuffer, when: .init())
            }
        }
        #expect(encoder.outputFormat?.sampleRate == 44100)
    }

    @Test func test3Channel_withoutCrash() {
        let encoder = HaishinKit.AudioCodec()
        encoder.startRunning()
        if let sampleBuffer = CMAudioSampleBufferFactory.makeSilence(44100, numSamples: 256, channels: 3) {
            encoder.append(sampleBuffer)
        }
    }
}
