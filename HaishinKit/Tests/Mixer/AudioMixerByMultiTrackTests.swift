import AVFoundation
import Foundation
import Testing

@testable import HaishinKit

@Suite struct AudioMixerByMultiTrackTests {
    final class Result: AudioMixerDelegate {
        var outputs: [AVAudioPCMBuffer] = []
        var times: [AVAudioTime] = []
        var error: AudioMixerError?

        func audioMixer(_ audioMixer: some AudioMixer, track: UInt8, didInput buffer: AVAudioPCMBuffer, when: AVAudioTime) {
        }

        func audioMixer(_ audioMixer: some AudioMixer, didOutput audioFormat: AVAudioFormat) {
        }

        func audioMixer(_ audioMixer: some AudioMixer, didOutput audioBuffer: AVAudioPCMBuffer, when: AVAudioTime) {
            // The converter and output audio unit reuse their buffers on the next render.
            guard let copy = audioBuffer.clone() else {
                Issue.record("Failed to retain the mixer output")
                return
            }
            outputs.append(copy)
            times.append(when)
        }

        func audioMixer(_ audioMixer: some AudioMixer, errorOccurred error: AudioMixerError) {
            self.error = error
        }
    }

    @Test func keep44100() {
        let result = Result()
        let mixer = AudioMixerByMultiTrack()
        mixer.delegate = result
        mixer.settings = .init(
            sampleRate: 44100, channels: 1
        )
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(48000, numSamples: 1024, channels: 1)!)
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(48000, numSamples: 1024, channels: 1)!)
        #expect(mixer.outputFormat?.sampleRate == 44100)
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(44100, numSamples: 1024, channels: 1)!)
        #expect(mixer.outputFormat?.sampleRate == 44100)
        #expect(result.outputs.count == 2)
    }

    @Test func test44100to48000() {
        let mixer = AudioMixerByMultiTrack()
        mixer.settings = .init(
            sampleRate: 44100, channels: 1
        )
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(48000, numSamples: 1024, channels: 1)!)
        #expect(mixer.outputFormat?.sampleRate == 44100)
        mixer.settings = .init(
            sampleRate: 48000, channels: 1
        )
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(44100, numSamples: 1024, channels: 1)!)
        #expect(mixer.outputFormat?.sampleRate == 48000)
    }

    @Test func test48000_2ch() {
        let result = Result()
        let mixer = AudioMixerByMultiTrack()
        mixer.delegate = result
        mixer.settings = .init(
            sampleRate: 48000, channels: 2
        )
        mixer.append(1, buffer: CMAudioSampleBufferFactory.makeSinWave(48000, numSamples: 1024, channels: 2)!)
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(48000, numSamples: 1024, channels: 2)!)
        #expect(mixer.outputFormat?.channelCount == 2)
        #expect(mixer.outputFormat?.sampleRate == 48000)
        mixer.append(1, buffer: CMAudioSampleBufferFactory.makeSinWave(48000, numSamples: 1024, channels: 2)!)
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(48000, numSamples: 1024, channels: 2)!)
        #expect(result.outputs.count == 2)
        #expect(result.error == nil)
    }

    @Test(arguments: [16_384, 48_000], [1, 2])
    func longSecondaryPCMIsPreservedUntilTheMainTrackMixesIt(frameCount: Int, channels: UInt32) throws {
        for interleaved in [false, true] {
            try checkSecondaryPCM(frameCount: frameCount, channels: channels, interleaved: interleaved)
        }
    }

    @Test(arguments: [8192, 24_576, 480_000], [false, true])
    func secondaryPCMAfterAGapRetainsTheLastPacket(gap: Int, coreMedia: Bool) throws {
        let mixer = AudioMixerByMultiTrack()
        let result = Result()
        mixer.delegate = result
        func appendSecondary(_ pcm: AVAudioPCMBuffer, at position: Int) throws {
            let time = AVAudioTime(sampleTime: Int64(position), atRate: 48_000)
            if coreMedia {
                mixer.append(1, buffer: try #require(pcm.makeSampleBuffer(time)))
            } else {
                mixer.append(1, buffer: pcm, when: time)
            }
        }
        let silence = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000)).muted(true)
        let packet = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000))
        let signal = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000, numSamples: 12_288))
        mixer.append(0, buffer: silence, when: .init(sampleTime: 0, atRate: 48_000))
        try appendSecondary(packet, at: 1024)
        mixer.append(0, buffer: silence, when: .init(sampleTime: 1024, atRate: 48_000))
        try appendSecondary(signal, at: 2048 + gap)
        let padding = min(gap, 48_000)
        let tail = (1024 - padding % 1024) % 1024
        if tail > 0 {
            let end = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000, numSamples: tail))
            try appendSecondary(end, at: 2048 + gap + 12_288)
        }
        for position in stride(from: 2048, to: 2048 + padding + 12_288 + tail, by: 1024) {
            mixer.append(0, buffer: silence, when: .init(sampleTime: Int64(position), atRate: 48_000))
        }
        #expect(result.error == nil)
        try #require(result.outputs.count == 2 + (padding + tail) / 1024 + 12)
        for (index, buffer) in result.outputs.enumerated() {
            #expect(try hasSignal(buffer) == (index == 1 || index >= 2 + padding / 1024))
        }
    }

    @Test func secondaryPCMIncludesTheFramesAlreadyWaitingForMixing() throws {
        try checkSecondaryPCM(frameCount: 16_384, channels: 2, interleaved: false, prefix: 4096)
    }

    private func checkSecondaryPCM(frameCount: Int, channels: UInt32, interleaved: Bool, prefix: Int = 0) throws {
        let mixer = AudioMixerByMultiTrack()
        let result = Result()
        mixer.delegate = result
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: channels, interleaved: interleaved))
        func makePCM(_ frames: Int, value: Float) throws -> AVAudioPCMBuffer {
            let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            pcm.frameLength = AVAudioFrameCount(frames)
            let channels = try #require(pcm.floatChannelData)
            let planes = format.isInterleaved ? 1 : Int(format.channelCount)
            for index in 0..<planes {
                channels[index].update(repeating: value, count: frames * pcm.stride)
            }
            return pcm
        }
        let silence = try makePCM(1024, value: 0)
        mixer.append(0, buffer: silence, when: AVAudioTime(sampleTime: 0, atRate: 48_000))

        let total = (frameCount + 1023) / 1024 * 1024
        var submitted = 0
        for count in [prefix, frameCount - prefix, total - frameCount] where count > 0 {
            let signal = try makePCM(count, value: 0.25)
            mixer.append(1, buffer: signal, when: AVAudioTime(sampleTime: Int64(1024 + submitted), atRate: 48_000))
            submitted += count
        }
        for offset in stride(from: 1024, through: total, by: 1024) {
            mixer.append(0, buffer: silence, when: AVAudioTime(sampleTime: Int64(offset), atRate: 48_000))
        }

        #expect(result.error == nil)
        for (index, pcm) in result.outputs.enumerated() {
            #expect(result.times[index].sampleTime == Int64(index * 1024))
            #expect(pcm.frameLength == 1024)
            #expect(try hasSignal(pcm) == (index > 0))
        }
        #expect(result.outputs.count == 1 + total / 1024)
    }

    private func hasSignal(_ pcm: AVAudioPCMBuffer) throws -> Bool {
        let count = Int(pcm.frameLength)
        if let floats = pcm.floatChannelData {
            return UnsafeBufferPointer(start: floats[0], count: count).contains { abs($0) > 0.01 }
        }
        let integers = try #require(pcm.int16ChannelData)
        return UnsafeBufferPointer(start: integers[0], count: count).contains { $0.magnitude > 327 }
    }

    @Test func mutedSecondaryTrackStaysMutedAfterMainFormatChange() throws {
        let mixer = AudioMixerByMultiTrack()
        let result = Result()
        mixer.delegate = result
        mixer.settings = .init(tracks: [1: .init(volume: 0)])
        for rate in [48_000.0, 16_000.0] {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
            let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
            pcm.frameLength = 1024
            let channels = try #require(pcm.floatChannelData)
            func append(_ track: UInt8, at frame: Int64, value: Float) {
                for index in 0..<2 { channels[index].update(repeating: value, count: 1024) }
                mixer.append(track, buffer: pcm, when: AVAudioTime(sampleTime: frame, atRate: rate))
            }
            append(0, at: 0, value: 0)
            append(1, at: 1024, value: 0.25)
            append(0, at: 1024, value: 0)
        }
        #expect(result.error == nil)
        #expect(result.outputs.count == 4)
        for pcm in result.outputs {
            for plane in UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList) {
                let bytes = UnsafeRawBufferPointer(start: plane.mData, count: Int(plane.mDataByteSize))
                #expect(bytes.allSatisfy { $0 == 0 })
            }
        }
    }

    @Test func inputFormats() {
        let mixer = AudioMixerByMultiTrack()
        mixer.settings = .init(
            sampleRate: 44100, channels: 1
        )
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(48000, numSamples: 1024, channels: 1)!)
        mixer.append(1, buffer: CMAudioSampleBufferFactory.makeSinWave(44100, numSamples: 1024, channels: 1)!)
        let inputFormats = mixer.inputFormats
        #expect(inputFormats[0]?.sampleRate == 48000)
        #expect(inputFormats[1]?.sampleRate == 44100)
    }

    @Test(arguments: [UInt8(3), UInt8(8), UInt8(254)])
    func sparseMainTrackProducesOutput(track: UInt8) {
        let result = Result()
        let mixer = AudioMixerByMultiTrack()
        mixer.delegate = result
        mixer.settings = .init(sampleRate: 48000, channels: 2, mainTrack: track)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let start = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        for frame in 0..<4 {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
            buffer.frameLength = 1024
            for channel in 0..<2 {
                for sample in 0..<1024 { buffer.floatChannelData![channel][sample] = 0.1 }
            }
            let sampleTime = AVAudioFramePosition(frame * 1024)
            mixer.append(track, buffer: buffer, when: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: start + Double(sampleTime) / 48000), sampleTime: sampleTime, atRate: 48000))
        }
        #expect(result.error == nil)
        #expect(!result.outputs.isEmpty)
        #expect(mixer.outputFormat?.sampleRate == 48000)
        #expect(mixer.outputFormat?.channelCount == 2)
    }
}
