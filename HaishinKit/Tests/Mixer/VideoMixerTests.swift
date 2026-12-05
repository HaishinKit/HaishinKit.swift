import AVFoundation
import Foundation
import Testing

@testable import HaishinKit

@Suite struct VideoMixerTests {
    private final class Result: VideoMixerDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var received: [UInt8: Int] = [:]
        private var missingFormat = false
        private var outputs = 0
        private var outputColors: [[UInt8]] = []
        var counts: [UInt8: Int] { lock.withLock { received } }
        var sawMissingFormat: Bool { lock.withLock { missingFormat } }
        var outputCount: Int { lock.withLock { outputs } }
        var colors: [[UInt8]] { lock.withLock { outputColors } }

        func videoMixer(_ videoMixer: VideoMixer<Result>, track: UInt8, didInput sampleBuffer: CMSampleBuffer) {
            // Delegate configuration reads must be safe during synchronous delivery.
            let format = videoMixer.inputFormats[track]
            _ = videoMixer.settings
            lock.withLock {
                received[track, default: 0] += 1
                missingFormat = missingFormat || format == nil
            }
        }
        func videoMixer(_ videoMixer: VideoMixer<Result>, didOutput sampleBuffer: CMSampleBuffer) {
            var color: [UInt8] = []
            if let image = sampleBuffer.imageBuffer {
                CVPixelBufferLockBaseAddress(image, .readOnly)
                if let base = CVPixelBufferGetBaseAddress(image) {
                    let pixel = base.assumingMemoryBound(to: UInt8.self)
                    color = [pixel[0], pixel[1], pixel[2]]
                }
                CVPixelBufferUnlockBaseAddress(image, .readOnly)
            }
            lock.withLock { outputs += 1; outputColors.append(color) }
        }
    }

    // Owns immutable test buffers and a mixer whose synchronization is under test.
    private final class Fixture: @unchecked Sendable {
        let mixer = VideoMixer<Result>()
        let result = Result()
        let sample: CMSampleBuffer
        init() {
            sample = CMVideoSampleBufferFactory.makeSampleBuffer(width: 16, height: 16)!
            mixer.delegate = result
            mixer.settings = .init(mode: .offscreen)
        }
    }

    @Test func concurrentInputsSettingsResetsAndSnapshots() {
        let fixture = Fixture()
        let iterations = 10_000
        DispatchQueue.concurrentPerform(iterations: 4) { worker in
            switch worker {
            case 0, 1:
                for _ in 0..<iterations { fixture.mixer.append(UInt8(worker), sampleBuffer: fixture.sample) }
            case 2:
                for index in 0..<iterations {
                    fixture.mixer.settings = .init(mode: index.isMultiple(of: 2) ? .offscreen : .passthrough, mainTrack: UInt8(index % 2))
                    fixture.mixer.reset(UInt8(index % 2))
                }
            default:
                for _ in 0..<iterations { _ = fixture.mixer.inputFormats; _ = fixture.mixer.settings }
            }
        }
        #expect(fixture.result.counts == [0: iterations, 1: iterations])
        #expect(!fixture.result.sawMissingFormat)
        fixture.mixer.append(9, sampleBuffer: fixture.sample)
        #expect(fixture.mixer.inputFormats[9] != nil)
    }

    @Test func routingAndFormatSnapshotsKeepSynchronousSemantics() {
        let fixture = Fixture()
        fixture.mixer.settings = .init(mode: .passthrough, mainTrack: 1)
        fixture.mixer.append(0, sampleBuffer: fixture.sample)
        #expect(fixture.result.outputCount == 0)
        fixture.mixer.append(1, sampleBuffer: fixture.sample)
        #expect(fixture.result.outputCount == 1)
        let previous = fixture.mixer.inputFormats
        fixture.mixer.reset(1)
        #expect(previous[1] != nil && fixture.mixer.inputFormats[1] == nil)
        fixture.mixer.settings = .init(mode: .offscreen)
        fixture.mixer.append(1, sampleBuffer: fixture.sample)
        #expect(fixture.result.outputCount == 1)
        #expect(fixture.result.counts == [0: 1, 1: 2])
    }

    @Test func mutedPassthroughKeepsThePreviousPicture() {
        let fixture = Fixture()
        func frame(_ color: [UInt8]) -> CMSampleBuffer {
            let sample = CMVideoSampleBufferFactory.makeSampleBuffer(width: 16, height: 16)!
            let image = sample.imageBuffer!
            CVPixelBufferLockBaseAddress(image, [])
            for y in 0..<16 {
                let row = CVPixelBufferGetBaseAddress(image)!.advanced(by: y * CVPixelBufferGetBytesPerRow(image)).assumingMemoryBound(to: UInt8.self)
                for x in 0..<16 {
                    row[x * 4] = color[0]; row[x * 4 + 1] = color[1]; row[x * 4 + 2] = color[2]; row[x * 4 + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(image, [])
            return sample
        }
        fixture.mixer.settings = .init(mode: .passthrough)
        fixture.mixer.append(0, sampleBuffer: frame([255, 0, 0]))
        fixture.mixer.settings = .init(mode: .passthrough, isMuted: true)
        fixture.mixer.append(0, sampleBuffer: frame([0, 0, 255]))
        fixture.mixer.settings = .init(mode: .passthrough)
        fixture.mixer.append(0, sampleBuffer: frame([0, 255, 0]))
        #expect(fixture.result.colors == [[255, 0, 0], [255, 0, 0], [0, 255, 0]])
    }
}
