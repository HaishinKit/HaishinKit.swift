import AVFoundation
import CoreImage
import Foundation
import Lottie
import Testing

@testable import HaishinKit
@testable import LottieHaishinKit

@ScreenActor
struct LottieScreenObjectTests {
    private func animation() throws -> LottieAnimation {
        let url = try #require(Bundle.module.url(forResource: "moving-square", withExtension: "json"))
        return try LottieAnimation.from(data: Data(contentsOf: url))
    }

    private func render(
        _ object: LottieScreenObject,
        at timestamp: Double,
        size: CGSize = .init(width: 100, height: 100)
    ) async throws -> CIImage {
        let renderer = ScreenRendererByGPU(dynamicRangeMode: .sdr)
        renderer.bounds = CGRect(origin: .zero, size: size)
        renderer.presentationTimeStamp = CMTime(seconds: timestamp, preferredTimescale: 600)
        object.bounds = CGRect(origin: .zero, size: size)
        _ = object.makeImage(renderer)
        await object.waitForPendingFrame()
        return try #require(object.makeImage(renderer))
    }

    private func pixel(_ image: CIImage, x: Int, y: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        CIContext().render(
            image, toBitmap: &bytes, rowBytes: 4,
            bounds: CGRect(x: x, y: y, width: 1, height: 1),
            format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        )
        return bytes
    }

    @Test func rendersTransparentAnimationWithTopLeftCoordinates() async throws {
        let object = try await LottieScreenObject(animation: animation())
        let image = try await render(object, at: 10)
        let red = pixel(image, x: 15, y: 85)
        #expect(red[0] > 240)
        #expect(red[1] < 10)
        #expect(red[3] > 240)
        #expect(pixel(image, x: 15, y: 15)[3] == 0)
        #expect(object.duration == 2)
        #expect(!object.isPlaying)
        #expect(object.makeBounds(.zero).size == CGSize(width: 100, height: 100))
    }

    @Test func seekChangesRenderedContentAndPreservesTransparency() async throws {
        let object = try await LottieScreenObject(animation: animation())
        _ = try await render(object, at: 10)
        object.seek(to: 1)
        let image = try await render(object, at: 11)
        #expect(pixel(image, x: 75, y: 85)[0] > 240)
        #expect(pixel(image, x: 15, y: 85)[3] == 0)
        #expect(object.currentTime == 1)
    }

    @Test func timelineSupportsPauseResumeLoopAndStop() async throws {
        let object = try await LottieScreenObject(animation: animation())
        object.play()
        _ = try await render(object, at: 10)
        _ = try await render(object, at: 11)
        #expect(object.currentTime == 1)
        object.pause()
        _ = try await render(object, at: 100)
        #expect(object.currentTime == 1)
        object.play()
        _ = try await render(object, at: 101)
        _ = try await render(object, at: 102)
        #expect(object.currentTime == 2)
        #expect(!object.isPlaying)
        object.isLooping = true
        object.play()
        _ = try await render(object, at: 103)
        _ = try await render(object, at: 105.5)
        #expect(object.currentTime == 0.5)
        #expect(object.isPlaying)
        object.stop()
        #expect(object.currentTime == 0)
        #expect(!object.isPlaying)
    }

    @Test func aspectFitAndClippingPreserveObjectCoordinates() async throws {
        let object = try await LottieScreenObject(animation: animation())
        let image = try await render(object, at: 1, size: .init(width: 200, height: 100))
        #expect(pixel(image, x: 65, y: 85)[0] > 240)
        #expect(pixel(image, x: 15, y: 85)[3] == 0)
        let renderer = ScreenRendererByGPU(dynamicRangeMode: .sdr)
        renderer.bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        object.bounds = CGRect(x: -10, y: 90, width: 200, height: 100)
        let clipped = try #require(object.makeImage(renderer))
        #expect(clipped.extent == CGRect(x: 10, y: 90, width: 100, height: 10))
    }

    @Test func clearedAnimationDoesNotRestoreAnInFlightFrame() async throws {
        let object = try await LottieScreenObject(animation: animation())
        _ = try await render(object, at: 1)
        object.play()
        let renderer = ScreenRendererByGPU(dynamicRangeMode: .sdr)
        _ = object.makeImage(renderer)
        try await object.setAnimation(nil)
        await object.waitForPendingFrame()
        #expect(try #require(object.makeImage(renderer)).extent.isEmpty)
        #expect(object.duration == 0)
        #expect(!object.isPlaying)
    }

    @Test func screenCompositesAnimationAndClearsCachedOverlay() async throws {
        let object = try await LottieScreenObject(animation: animation())
        let screen = Screen()
        screen.size = .init(width: 100, height: 100)
        try screen.addChild(object)
        _ = screen.makeSampleBuffer(.init(timestamp: 1, targetTimestamp: 1.03))
        await object.waitForPendingFrame()
        let sample = try #require(screen.makeSampleBuffer(.init(timestamp: 2, targetTimestamp: 2.03)))
        let red = pixel(CIImage(cvPixelBuffer: try #require(sample.imageBuffer)), x: 15, y: 85)
        #expect(red[0] > 200)
        #expect(red[1] < 40)
        try await object.setAnimation(nil)
        let cleared = try #require(screen.makeSampleBuffer(.init(timestamp: 3, targetTimestamp: 3.03)))
        let black = pixel(CIImage(cvPixelBuffer: try #require(cleared.imageBuffer)), x: 15, y: 85)
        #expect(black[0] < 20)
    }

    @Test func rejectsInvalidTimelineWithoutReplacingLoadedAnimation() async throws {
        let valid = try animation()
        let object = try await LottieScreenObject(animation: valid)
        let url = try #require(Bundle.module.url(forResource: "moving-square", withExtension: "json"))
        let json = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "\"fr\": 30", with: "\"fr\": 0")
        let invalid = try LottieAnimation.from(data: Data(json.utf8))
        await #expect(throws: LottieScreenObject.Error.self) {
            try await object.setAnimation(invalid)
        }
        #expect(object.duration == 2)
        let image = try await render(object, at: 1)
        #expect(pixel(image, x: 15, y: 85)[0] > 240)
    }

    @Test func bundledCatProducesChangingTransparentFrames() async throws {
        let url = try #require(Bundle.module.url(forResource: "8-bit-cat", withExtension: "json"))
        let animation = try LottieAnimation.from(data: Data(contentsOf: url))
        let object = try await LottieScreenObject(animation: animation)
        let size = CGSize(width: 240, height: 160)
        let first = try await render(object, at: 1, size: size)
        object.seek(to: 0.25)
        let second = try await render(object, at: 2, size: size)
        let context = CIContext()
        func bytes(_ image: CIImage) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: 240 * 160 * 4)
            context.render(image, toBitmap: &data, rowBytes: 240 * 4,
                bounds: CGRect(origin: .zero, size: size), format: .RGBA8,
                colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return data
        }
        let start = bytes(first)
        let later = bytes(second)
        let alpha = stride(from: 3, to: start.count, by: 4).map { start[$0] }
        #expect(alpha.contains(0))
        #expect(alpha.contains { $0 > 240 })
        let framesDiffer = start != later
        #expect(framesDiffer)
    }

    @Test(arguments: [1, 2])
    func nestedAnimationUpdatesCompositedFrames(depth: Int) async throws {
        let object = try await LottieScreenObject(animation: animation())
        let screen = Screen()
        screen.size = .init(width: 100, height: 100)
        var group = ScreenObjectContainer()
        try group.addChild(object)
        for _ in 1..<depth {
            let outer = ScreenObjectContainer()
            try outer.addChild(group)
            group = outer
        }
        try screen.addChild(group)
        func frame(_ time: Double) throws -> CIImage {
            let sample = try #require(screen.makeSampleBuffer(.init(timestamp: time, targetTimestamp: time + 0.03)))
            return CIImage(cvPixelBuffer: try #require(sample.imageBuffer))
        }
        _ = try frame(1)
        await object.waitForPendingFrame()
        #expect(pixel(try frame(2), x: 15, y: 85)[0] > 200)
        object.seek(to: 1)
        _ = try frame(3)
        await object.waitForPendingFrame()
        let moved = try frame(4)
        #expect(pixel(moved, x: 75, y: 85)[0] > 200)
        #expect(pixel(moved, x: 15, y: 85)[0] < 20)
        object.play()
        _ = try frame(5)
        await object.waitForPendingFrame()
        _ = try frame(5.5)
        #expect(object.currentTime == 1.5)
        try await object.setAnimation(nil)
        #expect(pixel(try frame(6), x: 75, y: 85)[0] < 20)
    }

    @Test func clearingIntrinsicAnimationDoesNotCaptureWholeScreenHitTests() async throws {
        let object = try await LottieScreenObject(animation: animation())
        let screen = Screen()
        screen.size = .init(width: 400, height: 400)
        try screen.addChild(object)
        _ = screen.makeSampleBuffer(.init(timestamp: 1, targetTimestamp: 1.03))
        try await object.setAnimation(nil)
        _ = screen.makeSampleBuffer(.init(timestamp: 2, targetTimestamp: 2.03))
        #expect(object.bounds.isEmpty)
        #expect(ScreenObjectEditor(screen: screen).hitTest(CGPoint(x: 300, y: 300)) == nil)
    }
}
