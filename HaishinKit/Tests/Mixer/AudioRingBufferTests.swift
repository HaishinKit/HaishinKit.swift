import AVFoundation
import Foundation
import Testing

@testable import HaishinKit

@Suite struct AudioRingBufferTests {
    @Test(arguments: [false, true])
    func overlappingTimestampsDoNotMoveTheExpectedEndBackwards(hostOnly: Bool) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let ring = try #require(AudioRingBuffer(format))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        pcm.frameLength = 1024
        pcm.floatChannelData?.pointee.update(repeating: 1, count: 1024)
        for position: Int64 in [0, 1023, 2048, 3071, 4096, 5123] {
            let when = hostOnly ? AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: Double(position) / 48_000))
                                : AVAudioTime(sampleTime: position, atRate: 48_000)
            ring.append(pcm, when: when)
        }
        // Keep all six inputs, plus only the three frames actually missing at the end.
        try #require(ring.counts == 6 * 1024 + 3)
        let output = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(ring.counts)))
        output.frameLength = output.frameCapacity
        try #require(ring.render(output.frameLength, ioData: output.mutableAudioBufferList) == noErr)
        let samples = try #require(output.floatChannelData?.pointee)
        #expect((0..<Int(output.frameLength)).allSatisfy { samples[$0] == ((5120..<5123).contains($0) ? 0 : 1) })
    }

    @Test(arguments: [false, true])
    func partialPCMStaysBeforeGapsOnTheHostClock(drainAfterWrite: Bool) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let ring = try #require(AudioRingBuffer(format, bufferCounts: 2))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        let output = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        output.frameLength = 1024
        var received: [Float] = []
        func drain() -> Bool {
            while ring.isDataAvailable(1024) {
                guard ring.render(1024, ioData: output.mutableAudioBufferList) == noErr,
                      let samples = output.floatChannelData?.pointee else { return false }
                received.append(contentsOf: UnsafeBufferPointer(start: samples, count: 1024))
            }
            return true
        }
        for (position, count, value) in [(0, 512, 1), (1024, 128, 2), (1280, 128, 3), (1408, 640, 4)] {
            pcm.frameLength = AVAudioFrameCount(count)
            pcm.floatChannelData?.pointee.update(repeating: Float(value), count: count)
            let when = AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: Double(position) / 48_000))
            ring.append(pcm, when: when, drain: drainAfterWrite ? drain : nil)
        }
        #expect(drain())
        try #require(received.count == 2048)
        for (range, value) in [(0..<512, 1), (512..<1024, 0), (1024..<1152, 2),
                               (1152..<1280, 0), (1280..<1408, 3), (1408..<2048, 4)] {
            #expect(received[range].allSatisfy { $0 == Float(value) })
        }
        #expect(ring.counts == 0)
    }

    @Test(arguments: [false, true])
    func deviceCounterJumpsUseTheSharedHostClock(backwards: Bool) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let ring = try #require(AudioRingBuffer(format))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        pcm.frameLength = 1024
        pcm.floatChannelData?[0].update(repeating: 1, count: 1024)
        let first: Int64 = backwards ? 480_000 : 0
        let second: Int64 = backwards ? 0 : 480_000
        // Keep one missing packet across the switch, then detect a second
        // missing packet using only the new device's sample clock.
        ring.append(pcm, when: .init(hostTime: AVAudioTime.hostTime(forSeconds: 1), sampleTime: first, atRate: 48_000))
        let host = AVAudioTime.hostTime(forSeconds: 1 + 2048.0 / 48_000)
        ring.append(pcm, when: .init(hostTime: host, sampleTime: second, atRate: 48_000))
        ring.append(pcm, when: .init(sampleTime: second + 2048, atRate: 48_000))
        try #require(ring.counts == 5 * 1024)
        for value in [Float(1), 0, 1, 0, 1] {
            try #require(ring.render(1024, ioData: pcm.mutableAudioBufferList) == noErr)
            #expect(pcm.floatChannelData?[0][0] == value)
        }
    }

    @Test func hostClockJumpsKeepPCMAndResumeGapDetection() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let ring = try #require(AudioRingBuffer(format))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        let output = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        output.frameLength = 1024
        var packets: [Float] = []
        // The first jump completes a partial packet. Each jump is followed by a real gap.
        for (position, frames, value) in [(0, 512, 1), (480_000, 512, 2), (481_536, 1024, 3),
                                           (0, 1024, 4), (2048, 1024, 5)] {
            pcm.frameLength = AVAudioFrameCount(frames)
            pcm.floatChannelData?[0].update(repeating: Float(value), count: frames)
            let when = AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: Double(position) / 48_000))
            ring.append(pcm, when: when) {
                while ring.isDataAvailable(1024) {
                    guard ring.render(1024, ioData: output.mutableAudioBufferList) == noErr,
                          let samples = output.floatChannelData?[0] else { return false }
                    packets.append(samples[0])
                    packets.append(samples[1023])
                }
                return packets.count <= 12
            }
        }
        #expect(packets == [1, 2, 0, 0, 3, 3, 4, 4, 0, 0, 5, 5])
        #expect(ring.counts == 0)
    }

    @Test func longInputWrapsWithAPartialPacketAlreadyQueued() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let ring = try #require(AudioRingBuffer(format, bufferCounts: 3))
        let output = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        output.frameLength = 1024
        let samples = try #require(output.floatChannelData?.pointee)
        var written = 0
        var read = 0
        for count in [257, 48_000, 895] {
            let source = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
            source.frameLength = AVAudioFrameCount(count)
            let channel = try #require(source.floatChannelData?.pointee)
            for index in 0..<count { channel[index] = Float(written + index) }
            ring.append(source, when: AVAudioTime(sampleTime: Int64(written), atRate: 48_000)) {
                while ring.isDataAvailable(1024) {
                    guard ring.render(1024, ioData: output.mutableAudioBufferList) == noErr else { return false }
                    #expect((0..<1024).allSatisfy { samples[$0] == Float(read + $0) })
                    read += 1024
                }
                return true
            }
            written += count
        }
        #expect(read == written)
        #expect(ring.counts == 0)
    }

    @Test func monoAppendSampleBuffer_920() throws {
        try appendSampleBuffer(920, channels: 1)
    }

    @Test func monoAppendSampleBuffer_1024() throws {
        try appendSampleBuffer(1024, channels: 1)
    }

    @Test func monoAppendSampleBuffer_overrun() throws {
        let numSamples = 1024 * 4
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 44100,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: 0xc,
            mBytesPerPacket: 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        let format = AVAudioFormat(streamDescription: &asbd)
        let buffer = AudioRingBuffer(format!, bufferCounts: 3) // 1024 * 3
        guard
            let readBuffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(streamDescription: &asbd)!, frameCapacity: AVAudioFrameCount(1024)),
            let sinWave = CMAudioSampleBufferFactory.makeSinWave(44100, numSamples: numSamples, channels: 1) else {
            return
        }
        readBuffer.frameLength = 1024
        let samples = try #require(readBuffer.int16ChannelData?.pointee)
        buffer?.append(sinWave)
        for _ in 0..<4 {
            #expect(buffer?.isDataAvailable(1024) == true)
            #expect(buffer?.render(1024, ioData: readBuffer.mutableAudioBufferList) == noErr)
            #expect(UnsafeBufferPointer(start: samples, count: 1024).contains { $0 != 0 })
        }
        #expect(buffer?.isDataAvailable(1024) == false)
        #expect(buffer?.render(UInt32(1024), ioData: readBuffer.mutableAudioBufferList) != noErr)
    }

    @Test func stereoAppendSampleBuffer_920() throws {
        try appendSampleBuffer(920, channels: 2)
    }

    @Test func stereoAppendSampleBuffer_1024() throws {
        try appendSampleBuffer(1024, channels: 2)
    }

    private func appendSampleBuffer(_ numSamples: Int, channels: UInt32) throws {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 44100,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: 0xc,
            mBytesPerPacket: 2 * channels,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2 * channels,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        let format = AVAudioFormat(streamDescription: &asbd)
        let buffer = AudioRingBuffer(format!, bufferCounts: 3)
        guard
            let readBuffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(streamDescription: &asbd)!, frameCapacity: AVAudioFrameCount(numSamples)),
            let sinWave = CMAudioSampleBufferFactory.makeSinWave(44100, numSamples: numSamples, channels: channels) else {
            return
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(readBuffer.mutableAudioBufferList)
        readBuffer.frameLength = AVAudioFrameCount(numSamples)
        for _ in 0..<30 {
            buffer?.append(sinWave)
            readBuffer.int16ChannelData?[0].update(repeating: 0, count: numSamples)
            #expect(buffer?.render(UInt32(numSamples), ioData: readBuffer.mutableAudioBufferList) == noErr)
            #expect(try sinWave.dataBuffer?.dataBytes().bytes == Data(bytes: bufferList[0].mData!, count: numSamples * Int(channels) * 2).bytes)
        }
    }
}
