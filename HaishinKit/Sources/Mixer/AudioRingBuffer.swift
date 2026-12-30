import Accelerate
import AVFoundation
import CoreAudio
import CoreMedia
import Foundation

final class AudioRingBuffer {
    private static let bufferCounts: UInt32 = 16
    private static let numSamples: UInt32 = 1024

    var counts: Int {
        if tail <= head {
            return head - tail
        }
        return Int(outputBuffer.frameLength) - tail + head
    }

    private var head = 0
    private var tail = 0
    private var nextSample: AVAudioFramePosition?
    private var nextHostFrame: AVAudioFramePosition?
    private var previousWasCoreMedia = false
    private let inputFormat: AVAudioFormat
    private let inputBuffer: AVAudioPCMBuffer
    private var outputBuffer: AVAudioPCMBuffer

    init?(_ inputFormat: AVAudioFormat, bufferCounts: UInt32 = AudioRingBuffer.bufferCounts) {
        guard
            let inputBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: Self.numSamples) else {
            return nil
        }
        // Keep one frame free so matching head and tail always denotes an empty ring.
        guard bufferCounts > 0, bufferCounts <= (UInt32.max - 1) / Self.numSamples,
              let outputBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: Self.numSamples * bufferCounts + 1) else {
            return nil
        }
        self.inputFormat = inputFormat
        self.inputBuffer = inputBuffer
        self.outputBuffer = outputBuffer
        self.outputBuffer.frameLength = self.outputBuffer.frameCapacity
    }

    func isDataAvailable(_ inNumberFrames: UInt32) -> Bool {
        return inNumberFrames <= counts
    }

    // Secondary tracks cannot drain until the next main-track render. Keep
    // space for one long converted interval plus the normal buffering window.
    // Size by the interval, not the accumulated lag behind a stalled main track.
    private func reserveForMixing(frames: Int, sampleRate: Double) {
        guard frames > 0, sampleRate > 0 else { return }
        let converted = (Double(frames) * inputFormat.sampleRate / sampleRate).rounded(.up)
        let window = Int(Self.numSamples * Self.bufferCounts)
        let capacity = Int(outputBuffer.frameLength)
        let buffered = counts
        // A previous conversion may complete a partial packet during this append.
        let required = converted + Double(Self.numSamples)
        guard required + Double(min(buffered, window)) >= Double(capacity),
              let size = AVAudioFrameCount(exactly: required + Double(window) + 1),
              let larger = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: size) else { return }
        larger.frameLength = size
        let previous = outputBuffer
        let first = min(buffered, capacity - tail)
        let start = tail
        outputBuffer = larger
        head = 0
        tail = 0
        if first > 0 { _ = write(previous, offset: start, count: first) }
        if buffered > first { _ = write(previous, offset: 0, count: buffered - first) }
    }

    func append(_ sampleBuffer: CMSampleBuffer, mixingBuffer: AudioRingBuffer? = nil, drain: (() -> Bool)? = nil) {
        guard sampleBuffer.dataReadiness == .ready, sampleBuffer.presentationTimeStamp.isNumeric,
              sampleBuffer.numSamples <= Int32.max,
              let position = Int64(exactly: (sampleBuffer.presentationTimeStamp.seconds * inputFormat.sampleRate).rounded()) else { return }
        let flags = sampleBuffer.formatDescription?.audioStreamBasicDescription?.mFormatFlags ?? 0
        let swap = flags & kLinearPCMFormatFlagIsBigEndian != 0 && inputFormat.commonFormat == .pcmFormatInt16
        append(frames: sampleBuffer.numSamples, sample: nil, hostFrame: position, coreMedia: true,
               mixingBuffer: mixingBuffer, drain: drain) { offset, count in
            inputBuffer.frameLength = AVAudioFrameCount(count)
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
                sampleBuffer, at: Int32(offset), frameCount: Int32(count), into: inputBuffer.mutableAudioBufferList
            ) == noErr else { return false }
            if swap {
                for plane in UnsafeMutableAudioBufferListPointer(inputBuffer.mutableAudioBufferList) {
                    let length = Int(plane.mDataByteSize)
                    var image = vImage_Buffer(data: plane.mData, height: 1, width: vImagePixelCount(length / 2), rowBytes: length)
                    vImageByteSwap_Planar16U(&image, &image, vImage_Flags(kvImageNoFlags))
                }
            }
            return write(inputBuffer, offset: 0, count: count)
        }
    }

    func append(_ buffer: AVAudioPCMBuffer, when: AVAudioTime, mixingBuffer: AudioRingBuffer? = nil,
                drain: (() -> Bool)? = nil) {
        let sample = when.isSampleTimeValid ? when.sampleTime : nil
        let hostFrame = when.isHostTimeValid
            ? Int64(exactly: (AVAudioTime.seconds(forHostTime: when.hostTime) * inputFormat.sampleRate).rounded())
            : nil
        append(frames: Int(buffer.frameLength), sample: sample, hostFrame: hostFrame,
               coreMedia: false, mixingBuffer: mixingBuffer, drain: drain) { offset, count in
            write(buffer, offset: offset, count: count)
        }
    }

    // Convert between bounded writes. The converter may retain a partial packet
    // in the ring, and a delegate can stop the codec during a drain.
    private func append(frames: Int, sample: Int64?, hostFrame: Int64?, coreMedia: Bool,
                        mixingBuffer: AudioRingBuffer?, drain: (() -> Bool)?, write: (Int, Int) -> Bool) {
        guard frames > 0 else { return }
        let window = UInt64(Self.bufferCounts * Self.numSamples)
        // Small overlaps must not move the expected end backwards.
        var sampleStart = sample.map { max($0, nextSample ?? $0) }
        var hostStart = hostFrame.map { max($0, nextHostFrame ?? $0) }
        var gap: Int64 = 0
        if let sample, let nextSample {
            let (delta, overflow) = sample.subtractingReportingOverflow(nextSample)
            // A device switch can change the counter origin while host time
            // stays continuous. Keep the real host gap and rebase the counter.
            if (overflow || delta.magnitude > window), let hostFrame, let nextHostFrame,
               case let (hostGap, false) = hostFrame.subtractingReportingOverflow(nextHostFrame),
               hostGap.magnitude <= window {
                gap = hostGap
                sampleStart = sample
            } else {
                guard !overflow else { return }
                gap = delta
            }
        } else if let hostFrame, let nextHostFrame {
            let (delta, overflow) = hostFrame.subtractingReportingOverflow(nextHostFrame)
            // A relative PTS and system uptime can differ by days. Retain
            // gaps on a single PTS timeline when no clock switch is involved.
            if !(coreMedia && previousWasCoreMedia) && (overflow || delta.magnitude > window) {
                hostStart = hostFrame
            } else {
                guard !overflow else { return }
                gap = delta
            }
        }
        guard max(sampleStart ?? 0, hostStart ?? 0) <= Int64.max - Int64(frames) else { return }
        if drain == nil, frames >= outputBuffer.frameLength {
            reserveForMixing(frames: frames, sampleRate: inputFormat.sampleRate)
        }
        let capacity = Int(outputBuffer.frameLength)
        // Insert silence after previously queued PCM. A non-draining monitor
        // or mixer bus must keep room for the actual input in its finite ring.
        var silence = max(0, Int(gap))
        if let mixingBuffer {
            // A secondary bus cannot drain during this append. Budget for both
            // the converted gap and the PCM. A bad timestamp must not allocate
            // arbitrarily many seconds of silence ahead of the real samples.
            let second = UInt32(exactly: inputFormat.sampleRate.rounded(.up)) ?? 0
            silence = min(silence, Int(max(Self.bufferCounts * Self.numSamples, second)))
            mixingBuffer.reserveForMixing(frames: frames + silence, sampleRate: inputFormat.sampleRate)
        }
        if drain == nil { silence = min(silence, capacity - 1 - counts - frames) }
        if silence > 0 {
            inputBuffer.frameLength = inputBuffer.frameCapacity
            for plane in UnsafeMutableAudioBufferListPointer(inputBuffer.mutableAudioBufferList) {
                if let data = plane.mData { memset(data, 0, Int(plane.mDataByteSize)) }
            }
            while silence > 0 {
                let count = min(silence, Int(Self.numSamples))
                guard counts + count < capacity, self.write(inputBuffer, offset: 0, count: count) else { return }
                silence -= count
                guard drain?() != false else { return }
            }
        }
        var offset = 0
        while offset < frames {
            let count = min(frames - offset, Int(Self.numSamples))
            guard counts + count < capacity, write(offset, count) else { return }
            offset += count
            nextSample = sampleStart.map { $0 + Int64(offset) }
            nextHostFrame = hostStart.map { $0 + Int64(offset) }
            previousWasCoreMedia = coreMedia
            guard drain?() != false else { return }
        }
    }

    private func write(_ buffer: AVAudioPCMBuffer, offset: Int, count: Int) -> Bool {
        let bytesPerFrame = Int(inputFormat.streamDescription.pointee.mBytesPerFrame)
        let capacity = Int(outputBuffer.frameLength)
        let first = min(count, capacity - head)
        let destination = UnsafeMutableAudioBufferListPointer(outputBuffer.mutableAudioBufferList)
        return withExtendedLifetime(buffer) {
            // audioBufferList exposes the byte lengths for the valid frames in each plane.
            let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
            guard source.count == destination.count, bytesPerFrame > 0 else { return false }
            for index in source.indices {
                guard let data = source[index].mData, let target = destination[index].mData,
                      (offset + count) * bytesPerFrame <= Int(source[index].mDataByteSize) else { return false }
                let start = data.advanced(by: offset * bytesPerFrame)
                memcpy(target.advanced(by: head * bytesPerFrame), start, first * bytesPerFrame)
                if first < count {
                    memcpy(target, start.advanced(by: first * bytesPerFrame), (count - first) * bytesPerFrame)
                }
            }
            head = (head + count) % capacity
            return true
        }
    }

    func render(_ inNumberFrames: UInt32, ioData: UnsafeMutablePointer<AudioBufferList>?) -> OSStatus {
        let source = UnsafeMutableAudioBufferListPointer(outputBuffer.mutableAudioBufferList)
        guard let destination = UnsafeMutableAudioBufferListPointer(ioData), destination.count == source.count,
              isDataAvailable(inNumberFrames) else { return -1 }
        let bytesPerFrame = Int(inputFormat.streamDescription.pointee.mBytesPerFrame)
        let capacity = Int(outputBuffer.frameLength)
        let frames = Int(inNumberFrames)
        let first = min(frames, capacity - tail)
        for index in source.indices {
            guard let data = source[index].mData, let target = destination[index].mData,
                  Int(inNumberFrames) * bytesPerFrame <= Int(destination[index].mDataByteSize) else { return -1 }
            if first > 0 {
                memcpy(target, data.advanced(by: tail * bytesPerFrame), first * bytesPerFrame)
            }
            if first < frames {
                memcpy(target.advanced(by: first * bytesPerFrame), data, (frames - first) * bytesPerFrame)
            }
        }
        tail = (tail + frames) % capacity
        return noErr
    }

    func reset() {
        head = 0
        tail = 0
        nextSample = nil
        nextHostFrame = nil
        previousWasCoreMedia = false
    }
}
