import AVFoundation
import Foundation
import HaishinKit

final class AudioEngineCapture {
    let buffers = AsyncStream<(AVAudioPCMBuffer, AVAudioTime)>.makeStream(bufferingPolicy: .bufferingNewest(4))

    private(set) var isRunning = false
    private var audioEngine = AVAudioEngine()

    func startCaptureIfNeeded() {
        guard isRunning else {
            return
        }
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine = AVAudioEngine()
        do {
            try startCapture()
        } catch {
            logger.warn(error)
        }
    }

    private func startCapture() throws {
        let input = audioEngine.inputNode
        let mixer = audioEngine.mainMixerNode
        let format = input.inputFormat(forBus: 0)
        let continuation = buffers.continuation
        audioEngine.connect(input, to: mixer, format: format)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, when in
            // The engine can reuse the tap's storage as soon as this callback returns.
            guard buffer.frameLength > 0,
                  let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return }
            copy.frameLength = buffer.frameLength
            let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
            let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
            guard source.count == destination.count else { return }
            for index in source.indices {
                guard let from = source[index].mData, let to = destination[index].mData,
                      source[index].mDataByteSize >= destination[index].mDataByteSize else { return }
                memcpy(to, from, Int(destination[index].mDataByteSize))
            }
            continuation.yield((copy, when))
        }
        audioEngine.prepare()
        try audioEngine.start()
    }
}

extension AudioEngineCapture: Runner {
    // MARK: Runner
    func startRunning() {
        guard !isRunning else {
            return
        }
        do {
            try startCapture()
            isRunning = true
        } catch {
            audioEngine.inputNode.removeTap(onBus: 0)
            logger.error(error)
        }
    }

    func stopRunning() {
        guard isRunning else {
            return
        }
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        isRunning = false
    }
}
