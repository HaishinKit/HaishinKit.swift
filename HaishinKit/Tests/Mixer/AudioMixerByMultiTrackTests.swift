import AVFoundation
import Foundation
import Testing

@testable import HaishinKit

@Suite struct AudioMixerByMultiTrackTests {
    final class Result: AudioMixerDelegate {
        var outputs: [AVAudioPCMBuffer] = []
        var error: AudioMixerError?

        func audioMixer(_ audioMixer: some AudioMixer, track: UInt8, didInput buffer: AVAudioPCMBuffer, when: AVAudioTime) {
        }

        func audioMixer(_ audioMixer: some AudioMixer, didOutput audioFormat: AVAudioFormat) {
        }

        func audioMixer(_ audioMixer: some AudioMixer, didOutput audioBuffer: AVAudioPCMBuffer, when: AVAudioTime) {
            outputs.append(audioBuffer)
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
        // #expect(result.outputs.count == 2)
        // #expect(result.error == nil)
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
