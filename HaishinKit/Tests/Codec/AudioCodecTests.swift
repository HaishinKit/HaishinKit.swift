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
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1024, timescale: 48_000),
                                        presentationTimeStamp: CMTime(value: 0, timescale: 48_000), decodeTimeStamp: .invalid)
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
        decoder.stopRunning()
    }

    @Test func outgoingAudioSubscriptionsEndOnReplacementAndStop() async throws {
        let outgoing = OutgoingStream()
        let input = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000, numSamples: 8192))
        let replaced = outgoing.audioOutputStream
        outgoing.startRunning()
        let first = outgoing.audioOutputStream
        outgoing.append(input, when: AVAudioTime(hostTime: 0))
        outgoing.stopRunning()
        outgoing.startRunning()
        let second = outgoing.audioOutputStream
        outgoing.append(input, when: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: 1)))
        outgoing.stopRunning()

        // Read only after both runs to exercise queued delivery across a restart.
        var old = replaced.makeAsyncIterator()
        #expect(await old.next() == nil)
        var firstTimes: [AVAudioFramePosition] = []
        var secondTimes: [AVAudioFramePosition] = []
        for await (_, when) in first { firstTimes.append(when.sampleTime) }
        for await (_, when) in second { secondTimes.append(when.sampleTime) }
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
