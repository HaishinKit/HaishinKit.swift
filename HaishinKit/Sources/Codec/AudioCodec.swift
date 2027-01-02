import AVFoundation

/// Receives each buffer synchronously during append. The delegate may retain the buffer.
protocol AudioCodecDelegate: AnyObject, Sendable {
    func audioCodec(didOutput buffer: AVAudioBuffer, when: AVAudioTime)
}

/// The AudioCodec translate audio data to another format.
/// - seealso: https://developer.apple.com/library/ios/technotes/tn2236/_index.html
final class AudioCodec {
    static let defaultFrameCapacity: UInt32 = 1024
    static let defaultInputBuffersCursor = 0

    var settings: AudioCodecSettings = .default {
        didSet {
            if settings.invalidateConverter(oldValue) {
                inputFormat = nil
            } else {
                settings.apply(audioConverter, oldValue: oldValue)
            }
        }
    }

    var outputFormat: AVAudioFormat? {
        return audioConverter?.outputFormat
    }

    let encodingCounter = EncodedMediaCounter()
    weak var delegate: (any AudioCodecDelegate)?

    /// This instance is running to process(true) or not(false).
    private(set) var isRunning = false
    private(set) var inputFormat: AVAudioFormat? {
        didSet {
            guard inputFormat != oldValue else {
                return
            }
            inputBuffers.removeAll()
            inputBuffersCursor = Self.defaultInputBuffersCursor
            outputBuffers.removeAll()
            ringBuffer = nil
            audioConverter = makeAudioConverter()
            if isRunning, audioConverter != nil, settings.format != .pcm {
                encodingCounter.start()
            } else {
                encodingCounter.stop()
            }
            guard let inputFormat, inputFormat.formatDescription.mediaSubType == .linearPCM else { return }
            for _ in 0..<settings.format.inputBufferCounts {
                if let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: Self.defaultFrameCapacity) {
                    inputBuffers.append(buffer)
                }
            }
        }
    }
    private var audioTime = AudioTime()
    private var ringBuffer: AudioRingBuffer?
    private var inputBuffers: [AVAudioPCMBuffer] = []
    private var outputBuffers: [AVAudioBuffer] = []
    private var audioConverter: AVAudioConverter?
    private var inputBuffersCursor = AudioCodec.defaultInputBuffersCursor
    private var runID: UInt64 = 0

    // An MPEG-TS sample can contain multiple ADTS packets on a 90 kHz timeline.
    func append(_ sampleBuffer: CMSampleBuffer) {
        guard isRunning, settings.format == .pcm,
              let description = sampleBuffer.formatDescription, let block = sampleBuffer.dataBuffer,
              let asbd = description.audioStreamBasicDescription, asbd.mFormatID == kAudioFormatMPEG4AAC,
              let rate = CMTimeScale(exactly: asbd.mSampleRate), rate > 0, sampleBuffer.presentationTimeStamp.isNumeric else { return }
        if inputFormat?.formatDescription != description {
            inputFormat = AVAudioFormat(cmAudioFormatDescription: description)
        }
        guard let inputFormat, let audioConverter else { return }
        let frames = Int64(asbd.mFramesPerPacket == 0 ? 1024 : asbd.mFramesPerPacket)
        var position = CMTimeConvertScale(sampleBuffer.presentationTimeStamp, timescale: rate, method: .default)
        var offset = 0
        for index in 0..<sampleBuffer.numSamples {
            let size = sampleBuffer.sampleSize(at: index)
            guard size > ADTSHeader.size, size <= block.dataLength - offset,
                  let length = UInt32(exactly: size - ADTSHeader.size) else { return }
            let packet = AVAudioCompressedBuffer(format: inputFormat, packetCapacity: 1, maximumPacketSize: Int(length))
            guard CMBlockBufferCopyDataBytes(block, atOffset: offset + ADTSHeader.size,
                                             dataLength: Int(length), destination: packet.data) == noErr else { return }
            packet.packetDescriptions?.pointee = .init(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: length)
            packet.packetCount = 1
            packet.byteLength = length
            guard convert(audioConverter, packet: packet, when: position.makeAudioTime()) else { return }
            position = position + CMTime(value: frames, timescale: rate)
            offset += size
        }
    }

    func append(_ audioBuffer: AVAudioBuffer, when: AVAudioTime) {
        guard isRunning else { return }
        inputFormat = audioBuffer.format
        guard let audioConverter else {
            return
        }
        if let audioBuffer = audioBuffer as? AVAudioPCMBuffer {
            if !audioTime.hasAnchor {
                let rate = audioConverter.outputFormat.sampleRate
                if when.isHostTimeValid {
                    audioTime.anchor(when.makeTime(), sampleRate: rate)
                } else {
                    audioTime.anchor(when, sampleRate: rate)
                }
            }
            ringBuffer?.append(audioBuffer, when: when) {
                self.convert(audioConverter, packet: nil, when: when)
            }
        } else if let packet = audioBuffer as? AVAudioCompressedBuffer {
            _ = convert(audioConverter, packet: packet, when: when)
        }
    }

    private func convert(_ audioConverter: AVAudioConverter, packet: AVAudioCompressedBuffer?, when: AVAudioTime) -> Bool {
        let runID = self.runID
        var error: NSError?
        var pendingPacket = packet
        var outputStatus: AVAudioConverterOutputStatus = .endOfStream
        repeat {
            let outputBuffer = self.outputBuffer
            outputStatus = audioConverter.convert(to: outputBuffer, error: &error) { inNumberFrames, inputStatus in
                // An owned compressed packet can be borrowed directly by the synchronous converter.
                if let compressed = pendingPacket {
                    pendingPacket = nil
                    inputStatus.pointee = .haveData
                    return compressed
                }
                guard !self.inputBuffers.isEmpty, let ringBuffer = self.ringBuffer, ringBuffer.isDataAvailable(inNumberFrames) else {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                let buffer = self.inputBuffers[self.inputBuffersCursor]
                guard inNumberFrames <= buffer.frameCapacity else {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                buffer.frameLength = inNumberFrames
                guard ringBuffer.render(inNumberFrames, ioData: buffer.mutableAudioBufferList) == noErr else {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                self.inputBuffersCursor = (self.inputBuffersCursor + 1) % self.inputBuffers.count
                inputStatus.pointee = .haveData
                return buffer
            }
            // A complete short packet (e.g. 960-frame Opus) can leave the PCM
            // destination partially filled when the converter asks for more input.
            let hasPartialPCM = outputStatus == .inputRanDry && ((outputBuffer as? AVAudioPCMBuffer)?.frameLength ?? 0) > 0
            if outputStatus == .haveData || hasPartialPCM {
                // In 2.3 encoded timestamps identify the advanced packet boundary.
                // A decoded packet keeps the time supplied by the transport.
                if packet == nil {
                    audioTime.advanced(AVAudioFramePosition(audioConverter.outputFormat.streamDescription.pointee.mFramesPerPacket))
                }
                if let compressed = outputBuffer as? AVAudioCompressedBuffer, let generation = encodingCounter.generation {
                    encodingCounter.record(bytes: Int(compressed.byteLength), outputs: Int(compressed.packetCount), generation: generation)
                }
                delegate?.audioCodec(didOutput: outputBuffer, when: packet == nil ? audioTime.at : when)
                // The delegate can replace the converter or restart this same instance.
                guard isRunning, self.runID == runID, self.audioConverter === audioConverter else { return false }
            } else {
                releaseOutputBuffer(outputBuffer)
            }
        } while(outputStatus == .haveData && settings.format != .pcm)
        return outputStatus != .error
    }

    private func makeAudioConverter() -> AVAudioConverter? {
        guard
            let inputFormat,
            let outputFormat = settings.format.makeOutputAudioFormat(inputFormat, sampleRate: settings.sampleRate, channelMap: settings.channelMap) else {
            return nil
        }
        let converter = AVAudioConverter(from: inputFormat, to: outputFormat)
        settings.apply(converter, oldValue: nil)
        if inputFormat.formatDescription.mediaSubType == .linearPCM {
            ringBuffer = AudioRingBuffer(inputFormat)
        }
        if self.outputFormat?.sampleRate != outputFormat.sampleRate {
            audioTime.reset()
        }
        if logger.isEnabledFor(level: .info) {
            logger.info("converter:", converter ?? "nil", ",inputFormat:", inputFormat, ",outputFormat:", outputFormat)
        }
        return converter
    }
}

extension AudioCodec: Codec {
    // MARK: Codec
    typealias Buffer = AVAudioBuffer

    var outputBuffer: AVAudioBuffer {
        guard let outputFormat = audioConverter?.outputFormat else {
            return .init()
        }
        if outputBuffers.isEmpty {
            for _ in 0..<settings.format.outputBufferCounts {
                outputBuffers.append(settings.format.makeAudioBuffer(outputFormat) ?? .init())
            }
        }
        return outputBuffers.removeFirst()
    }

    func releaseOutputBuffer(_ buffer: AVAudioBuffer) {
        outputBuffers.append(buffer)
    }
}

extension AudioCodec: Runner {
    // MARK: Running
    func startRunning() {
        guard !isRunning else {
            return
        }
        audioTime.reset()
        ringBuffer?.reset()
        audioConverter?.reset()
        if audioConverter != nil, settings.format != .pcm { encodingCounter.start() }
        inputBuffersCursor = Self.defaultInputBuffersCursor
        runID &+= 1
        isRunning = true
    }

    func stopRunning() {
        guard isRunning else {
            return
        }
        isRunning = false
        encodingCounter.stop()
    }
}
