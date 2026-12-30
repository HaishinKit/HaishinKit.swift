import AVFoundation
import Foundation
import Testing

@testable import HaishinKit

@Suite struct AudioMixerBySingleTrackTests {
    final class Result: AudioMixerDelegate {
        var outputs: [AVAudioPCMBuffer] = []
        var times: [AVAudioTime] = []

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
        }
    }

    @Test func removingTrackOverrideRestoresDefaultMuteState() throws {
        let mixer = AudioMixerBySingleTrack()
        let result = Result()
        mixer.delegate = result
        mixer.settings = .init(tracks: [0: .init(isMuted: true)])
        let signal = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000))
        mixer.append(0, buffer: signal, when: AVAudioTime(sampleTime: 0, atRate: 48_000))
        mixer.settings = .default
        mixer.append(0, buffer: signal, when: AVAudioTime(sampleTime: 1024, atRate: 48_000))

        try #require(result.outputs.count == 2)
        #expect(isSilent(result.outputs[0]))
        #expect(!isSilent(result.outputs[1]))
    }

    @Test(arguments: [false, true])
    func removingChannelMapRestoresStereoOrder(multiTrack: Bool) throws {
        let mixer: any AudioMixer = multiTrack ? AudioMixerByMultiTrack() : AudioMixerBySingleTrack()
        let result = Result()
        mixer.delegate = result
        mixer.settings = .init(tracks: [0: .init(downmix: false, channelMap: [1, 0])])
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        pcm.frameLength = 1024
        pcm.floatChannelData?[0].update(repeating: 0.5, count: 1024)
        pcm.floatChannelData?[1].update(repeating: -0.5, count: 1024)
        mixer.append(0, buffer: pcm, when: .init(sampleTime: 0, atRate: 48_000))
        mixer.settings = .init(tracks: [0: .init(downmix: false)])
        mixer.append(0, buffer: pcm, when: .init(sampleTime: 1024, atRate: 48_000))
        try #require(result.outputs.count == 2)
        for (index, buffer) in result.outputs.enumerated() {
            if let data = buffer.floatChannelData {
                #expect((data[0][512] < 0) == (index == 0))
                #expect((data[1][512] > 0) == (index == 0))
            } else {
                let data = try #require(buffer.int16ChannelData)
                #expect((data[0][512] < 0) == (index == 0))
                #expect((data[1][512] > 0) == (index == 0))
            }
        }
    }

    @Test func switchingMainTrackDiscardsBufferedFramesAndClock() throws {
        let mixer = AudioMixerBySingleTrack()
        let result = Result()
        mixer.delegate = result
        let partial = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000, numSamples: 512))
        let silence = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000)).muted(true)
        mixer.append(0, buffer: partial, when: AVAudioTime(sampleTime: 0, atRate: 48_000))
        mixer.settings = .init(mainTrack: 1)
        mixer.append(1, buffer: silence, when: AVAudioTime(sampleTime: 512, atRate: 48_000))

        try #require(result.outputs.count == 1)
        #expect(result.times[0].makeTime() == CMTime(value: 512, timescale: 48_000))
        #expect(result.outputs[0].frameLength == 1024)
        #expect(isSilent(result.outputs[0]))
    }

    @Test(arguments: [16_384, 48 * 1024])
    func longCoreMediaPCMRetainsEveryInterval(frameCount: Int) throws {
        let mixer = AudioMixerBySingleTrack()
        let result = Result()
        mixer.delegate = result
        let signal = try #require(CMAudioSampleBufferFactory.makeSinWave(48_000, numSamples: frameCount, channels: 2))
        mixer.append(0, buffer: signal)

        #expect(result.outputs.count == frameCount / 1024)
        for (index, output) in result.outputs.enumerated() {
            #expect(result.times[index].sampleTime == Int64(index * 1024))
            #expect(!isSilent(output))
        }
    }

    @Test func deviceAndHostTimesOnlyMeasureGapsOnASharedClock() throws {
        let mixer = AudioMixerBySingleTrack()
        let result = Result()
        mixer.delegate = result
        let pcm = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000))
        let host = AVAudioTime.hostTime(forSeconds: 1)
        mixer.append(0, buffer: pcm, when: .init(sampleTime: 0, atRate: 48_000))
        mixer.append(0, buffer: pcm, when: .init(hostTime: host, sampleTime: 1024, atRate: 48_000))
        // The Core Media clock follows the host, with one packet genuinely missing.
        let next = try #require(pcm.makeSampleBuffer(.init(sampleTime: 48_000 + 2048, atRate: 48_000)))
        mixer.append(0, buffer: next)
        mixer.append(0, buffer: pcm, when: .init(sampleTime: 4096, atRate: 48_000))
        #expect(result.times.map(\.sampleTime) == [0, 1024, 2048, 3072, 4096])
        #expect(result.outputs.map(isSilent) == [false, false, true, false, false])
    }

    @Test(arguments: [false, true])
    func switchingBetweenCoreMediaAndDeviceTimeKeepsPCM(coreMediaFirst: Bool) throws {
        let mixer = AudioMixerBySingleTrack()
        let result = Result()
        mixer.delegate = result
        let pcm = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000))
        for (index, position) in [0, 481_024, 483_072, 0, 2048].enumerated() {
            if index.isMultiple(of: 2) == coreMediaFirst {
                let sample = try #require(pcm.makeSampleBuffer(.init(sampleTime: Int64(position), atRate: 48_000)))
                mixer.append(0, buffer: sample)
            } else {
                let host = AVAudioTime.hostTime(forSeconds: Double(position) / 48_000)
                let time = AVAudioTime(hostTime: host, sampleTime: Int64(index * 1024), atRate: 48_000)
                mixer.append(0, buffer: pcm, when: time)
            }
        }
        // Both clock changes preserve the signal. Only the short gaps need padding.
        try #require(result.outputs.count == 7)
        #expect(result.outputs.map(isSilent) == [false, false, true, false, false, true, false])
    }

    @Test func resamplingAdvancesOnTheOutputClock() throws {
        let mixer = AudioMixerBySingleTrack()
        let result = Result()
        mixer.delegate = result
        mixer.settings = .init(sampleRate: 48_000)
        let signal = try #require(AVAudioPCMBufferFactory.makeSinWave(16_000, numSamples: 4096))
        mixer.append(0, buffer: signal, when: AVAudioTime(sampleTime: 16_000, atRate: 16_000))
        try #require(result.times.count > 1)
        for (index, time) in result.times.enumerated() {
            #expect(time.sampleRate == 48_000)
            #expect(time.sampleTime == Int64(48_000 + index * 1024))
            #expect(!time.isHostTimeValid)
        }
    }

    private func isSilent(_ pcm: AVAudioPCMBuffer) -> Bool {
        UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList).allSatisfy { plane in
            UnsafeRawBufferPointer(start: plane.mData, count: Int(plane.mDataByteSize)).allSatisfy { $0 == 0 }
        }
    }

    @Test func keep44100_1ch() {
        let mixer = AudioMixerBySingleTrack()
        mixer.settings = .init(
            sampleRate: 44100, channels: 1
        )
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(48000, numSamples: 1024, channels: 1)!)
        #expect(mixer.outputFormat?.sampleRate == 44100)
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(44100, numSamples: 1024, channels: 1)!)
        #expect(mixer.outputFormat?.sampleRate == 44100)
    }

    @Test func test44100to48000_1ch() {
        let mixer = AudioMixerBySingleTrack()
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

    @Test func test44100to48000_4ch_2ch() {
        let result = Result()
        let mixer = AudioMixerBySingleTrack()
        mixer.delegate = result
        mixer.settings = .init(
            sampleRate: 44100, channels: 0
        )
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(48000, numSamples: 1024, channels: 4)!)
        #expect(mixer.outputFormat?.channelCount == 2)
        #expect(mixer.outputFormat?.sampleRate == 44100)
        mixer.settings = .init(
            sampleRate: 48000, channels: 0
        )
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(44100, numSamples: 1024, channels: 4)!)
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(44100, numSamples: 1024, channels: 4)!)
        #expect(mixer.outputFormat?.channelCount == 2)
        #expect(mixer.outputFormat?.sampleRate == 48000)
        #expect(result.outputs.count == 2)
    }

    @Test func test44100to48000_4ch() {
        let result = Result()
        let mixer = AudioMixerBySingleTrack()
        mixer.delegate = result
        mixer.settings = .init(
            sampleRate: 44100, channels: 0
        )
        mixer.settings.maximumNumberOfChannels = 4
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(48000, numSamples: 1024, channels: 4)!)
        #expect(mixer.outputFormat?.channelCount == 4)
        #expect(mixer.outputFormat?.sampleRate == 44100)
        mixer.settings = .init(
            sampleRate: 48000, channels: 0
        )
        mixer.settings.maximumNumberOfChannels = 4
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(44100, numSamples: 1024, channels: 4)!)
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(44100, numSamples: 1024, channels: 4)!)
        #expect(mixer.outputFormat?.channelCount == 4)
        #expect(mixer.outputFormat?.sampleRate == 48000)
        #expect(result.outputs.count == 2)
    }

    @Test func passthrough16000_48000() {
        let mixer = AudioMixerBySingleTrack()
        mixer.settings = .init(
            sampleRate: 0, channels: 1
        )
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(16000, numSamples: 1024, channels: 1)!)
        #expect(mixer.outputFormat?.sampleRate == 16000)
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(44100, numSamples: 1024, channels: 1)!)
        #expect(mixer.outputFormat?.sampleRate == 44100)
    }

    @Test func inputFormats() {
        let mixer = AudioMixerBySingleTrack()
        mixer.settings = .init(
            sampleRate: 44100, channels: 1
        )
        mixer.append(0, buffer: CMAudioSampleBufferFactory.makeSinWave(48000, numSamples: 1024, channels: 1)!)
        let inputFormats = mixer.inputFormats
        #expect(inputFormats[0]?.sampleRate == 48000)
    }
}
