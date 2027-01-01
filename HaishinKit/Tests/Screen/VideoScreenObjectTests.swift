import AVFoundation
import CoreImage
import Foundation
import Testing

@testable import HaishinKit

@ScreenActor
@Suite struct VideoObjectContainerTests {
    private final class UnboundedOverlay: ScreenObject {
        override func makeImage(_ renderer: some ScreenRenderer) -> CIImage? {
            CIImage(color: .white).cropped(to: CGRect(x: 24, y: 24, width: 16, height: 16))
                .composited(over: CIImage(color: .black))
        }
    }

    @Test func unboundedOverlayKeepsItsImageOrigin() async throws {
        let screen = Screen()
        screen.size = .init(width: 64, height: 64)
        let overlay = UnboundedOverlay()
        overlay.size = screen.size
        try screen.addChild(overlay)
        let sample = try #require(await screen.makeSampleBuffer(presentationTimeStamp: .zero, duration: CMTime(value: 1, timescale: 30)))
        let pixel = try #require(sample.imageBuffer)
        #expect(linearPixel(pixel)[0] > 0.8)
    }

    @Test(arguments: [false, true])
    func staleVideoIsClearedAcrossOffscreenRuns(modeChange: Bool) async throws {
        let source = Screen()
        source.size = .init(width: 64, height: 64)
        source.backgroundColor = CGColor(gray: 1, alpha: 1)
        let white = try #require(await source.makeSampleBuffer(presentationTimeStamp: CMTime(seconds: 1, preferredTimescale: 600), duration: CMTime(value: 1, timescale: 30)))
        let screen = Screen()
        screen.size = source.size
        screen.backgroundColor = CGColor(gray: 0, alpha: 1)
        let group = ScreenObjectContainer()
        try group.addChild(VideoScreenObject())
        try screen.addChild(group)
        screen.append(0, buffer: white)
        @ScreenActor func brightness(_ time: Double) async throws -> Float {
            let sample = try #require(await screen.makeSampleBuffer(presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 600), duration: CMTime(value: 1, timescale: 30)))
            return linearPixel(try #require(sample.imageBuffer))[0]
        }
        try #require(screen.prepareVideo(generation: 1))
        #expect(try await brightness(2) > 0.8)
        // A tick without a new frame in the same run should still show the last image.
        try #require(screen.prepareVideo(generation: 1))
        #expect(try await brightness(3) > 0.8)
        if modeChange {
            try #require(screen.prepareVideo(generation: 3))
            #expect(!screen.prepareVideo(generation: 1))
        } else {
            screen.reset()
            try #require(screen.prepareVideo(generation: 1))
        }
        #expect(try await brightness(4) < 0.05)
        screen.append(0, buffer: white)
        #expect(try await brightness(5) > 0.8)
    }

    @Test(arguments: [false, true])
    func hdrMixerPreservesSourceColorimetry(hdrInput: Bool) async throws {
        var buffer: CVPixelBuffer?
        let format = hdrInput ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA
        #expect(CVPixelBufferCreate(nil, 64, 64, format, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer) == kCVReturnSuccess)
        let image = try #require(buffer)
        if hdrInput {
            DynamicRangeMode.hdr.attach(image)
        } else {
            CVBufferSetAttachment(image, kCVImageBufferCGColorSpaceKey, CGColorSpace(name: CGColorSpace.sRGB)!, .shouldPropagate)
        }
        #expect(CVPixelBufferLockBaseAddress(image, []) == kCVReturnSuccess)
        if hdrInput {
            for plane in 0..<image.planeCount {
                let address = try #require(image.baseAddress(ofPlane: plane))
                let count = image.bytesPerRow(ofPlane: plane) * image.height(ofPlane: plane) / 2
                address.assumingMemoryBound(to: UInt16.self).initialize(repeating: (plane == 0 ? 940 : 512) << 6, count: count)
            }
        } else {
            let address = try #require(image.baseAddress).assumingMemoryBound(to: UInt8.self)
            let count = image.bytesPerRow * 64
            for offset in stride(from: 0, to: count, by: 4) {
                address[offset] = 224
                address[offset + 1] = 224
                address[offset + 2] = 224
                address[offset + 3] = 255
            }
        }
        #expect(CVPixelBufferUnlockBaseAddress(image, []) == kCVReturnSuccess)
        let reference = linearPixel(image)
        var description: CMVideoFormatDescription?
        #expect(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &description) == noErr)
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: .init(value: 1, timescale: 30), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        #expect(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: try #require(description), sampleTiming: &timing, sampleBufferOut: &sample) == noErr)
        let screen = Screen()
        screen.size = .init(width: 64, height: 64)
        screen.dynamicRangeMode = .hdr
        screen.append(0, buffer: try #require(sample))
        let result = try #require(await screen.makeSampleBuffer(presentationTimeStamp: CMTime(seconds: 1, preferredTimescale: 600), duration: CMTime(value: 1, timescale: 30)))
        let actual = linearPixel(try #require(result.imageBuffer))
        for channel in 0..<3 {
            #expect(abs(actual[channel] - reference[channel]) < 0.03)
        }
        if hdrInput { #expect(actual[0] > 1) }
    }

    private func linearPixel(_ image: CVPixelBuffer) -> [Float] {
        var pixel = [Float](repeating: 0, count: 4)
        CIContext().render(CIImage(cvPixelBuffer: image), toBitmap: &pixel, rowBytes: 16,
                           bounds: CGRect(x: 32, y: 32, width: 1, height: 1), format: .RGBAf,
                           colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020))
        return pixel
    }

    @Test func horizontalAlignmentBounds() async {
        let screen = Screen()

        let object1 = VideoScreenObject()
        object1.videoGravity = .resizeAspect
        object1.size = .init(width: 160, height: 90)
        object1.enqueue(CMVideoSampleBufferFactory.makeSampleBuffer(width: 900, height: 1600)!)
        object1.horizontalAlignment = .left

        let object2 = VideoScreenObject()
        object2.videoGravity = .resizeAspect
        object2.size = .init(width: 160, height: 90)
        object2.enqueue(CMVideoSampleBufferFactory.makeSampleBuffer(width: 900, height: 1600)!)
        object2.horizontalAlignment = .center

        let object3 = VideoScreenObject()
        object3.videoGravity = .resizeAspect
        object3.size = .init(width: 160, height: 90)
        object3.enqueue(CMVideoSampleBufferFactory.makeSampleBuffer(width: 900, height: 1600)!)
        object3.horizontalAlignment = .right

        try? screen.addChild(object1)
        try? screen.addChild(object2)
        try? screen.addChild(object3)

        if let sampleBuffer = CMVideoSampleBufferFactory.makeSampleBuffer(width: 1600, height: 900) {
            _ = await screen.render(sampleBuffer)
        }

        #expect(object1.bounds == .init(x: 0, y: 0, width: 50.625, height: 90))
        #expect(object2.bounds == .init(x: 774.6875, y: 0, width: 50.625, height: 90))
        #expect(object3.bounds == .init(x: 1549.375, y: 0, width: 50.625, height: 90))
    }
}
