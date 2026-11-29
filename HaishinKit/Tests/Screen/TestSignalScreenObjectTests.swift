import AVFoundation
import CoreImage
import Testing
@testable import HaishinKit

@ScreenActor
@Suite struct TestSignalScreenObjectTests {
    @Test func animatedFramesAndNestedInvalidation() throws {
        let signal = TestSignalScreenObject()
        let first = try #require(signal.image(at: CMTime(seconds: 100, preferredTimescale: 600)))
        #expect(signal.image(at: CMTime(seconds: 100, preferredTimescale: 600)) === first)
        let second = try #require(signal.image(at: CMTime(seconds: 101, preferredTimescale: 600)))
        #expect(first.dataProvider?.data != second.dataProvider?.data)
        let nested = ScreenObjectContainer()
        let root = ScreenObjectContainer()
        try nested.addChild(signal)
        try root.addChild(nested)
        root.shouldInvalidateLayout = false
        nested.shouldInvalidateLayout = false
        #expect(root.shouldInvalidateLayout)
        nested.isVisible = false
        #expect(!root.shouldInvalidateLayout)
        nested.isVisible = true
        #expect(root.shouldInvalidateLayout)
        #expect(signal.makeBounds(.zero).size == CGSize(width: 1280, height: 720))
    }

    @Test func animatedChildDoesNotRelayoutStaticSiblings() throws {
        let root = ScreenObjectContainer()
        root.size = CGSize(width: 1280, height: 720)
        let still = ImageScreenObject()
        still.ciImage = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 20, height: 20))
        try root.addChild(still)
        try root.addChild(TestSignalScreenObject())
        let renderer = ScreenRendererByGPU(dynamicRangeMode: .sdr)
        root.layout(renderer)
        #expect(!still.shouldInvalidateLayout)
        // A changed margin is only applied after explicit invalidation, per ScreenObject's contract.
        still.layoutMargin.left = 50
        root.layout(renderer)
        #expect(still.bounds.minX == 0)
        root.size.width = 1400
        root.layout(renderer)
        #expect(still.bounds.minX == 50)
    }

    @Test func sceneRoundTripRestoresBuiltInAndSettings()
 throws {
        let signal = TestSignalScreenObject(id: "signal")
        signal.frameRate = 60
        signal.size = CGSize(width: 640, height: 360)
        signal.layoutMargin.left = 12
        let root = ScreenObjectContainer(id: "root")
        try root.addChild(signal)
        let file = try SceneFile(snapshot: ScreenObjectSnapshotFactory().make(root))
        let loaded = try SceneFile(data: file.encoded())
        let restored = try #require(ScreenObjectFactory().make(loaded.snapshot)?.findById("signal") as? TestSignalScreenObject)
        #expect(restored.frameRate == 60)
        #expect(restored.size == signal.size)
        #expect(restored.layoutMargin.left == 12)
        #expect(loaded.resources.isEmpty)
        #expect(restored.elements == ["frameRate": "60"])
    }

    @Test func sharedBinarySceneFixture() throws {
        let url = try #require(Bundle.module.url(forResource: "test_signal", withExtension: "scene"))
        let file = try SceneFile(data: Data(contentsOf: url))
        let signal = try #require(ScreenObjectFactory().make(file.snapshot)?.findById("signal") as? TestSignalScreenObject)
        #expect(signal.frameRate == 60)
        #expect(signal.size == CGSize(width: 640, height: 360))
        #expect(file.resources.isEmpty)
    }

    @Test func sharedSceneFixture() throws {
        let url = try #require(Bundle.module.url(forResource: "test_signal_scene", withExtension: "json"))
        let file = try SceneFile(data: Data(contentsOf: url))
        let signal = try #require(ScreenObjectFactory().make(file.snapshot)?.findById("signal") as? TestSignalScreenObject)
        #expect(signal.frameRate == 60)
        #expect(signal.layoutMargin.top == 24)
        #expect(signal.layoutMargin.left == 16)
        #expect(signal.size == CGSize(width: 640, height: 360))
    }

    @Test func exactFractionalCadenceMatchesReferenceFrames() throws {
        let signal = TestSignalScreenObject()
        for frame in 0...12 {
            let image = try #require(signal.image(at: CMTime(value: 3000 + Int64(frame), timescale: 30)))
            let context = try #require(CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            TestSignalPattern.draw(in: context, width: 1280, height: 720, frame: Int64(frame))
            #expect(image.dataProvider?.data == context.makeImage()?.dataProvider?.data)
        }
    }

    @Test func emptyBoundsDoNotRetainTheOldRenderedSignal() throws {
        let renderer = ScreenRendererByGPU(dynamicRangeMode: .sdr)
        renderer.bounds = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let signal = TestSignalScreenObject()
        signal.size = CGSize(width: 640, height: 360)
        signal.layout(renderer)
        #expect(try #require(signal.makeImage(renderer)).extent.width == 640)
        signal.size = CGSize(width: 0, height: 360)
        signal.layout(renderer)
        #expect(try #require(signal.makeImage(renderer)).extent.isEmpty)
    }

    @Test func oddPatternWidthIsFullyPaintedAndMetadataSurvives() throws {
        let context = try #require(CGContext(data: nil, width: 641, height: 181, bitsPerComponent: 8, bytesPerRow: 641 * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        TestSignalPattern.draw(in: context, width: 641, height: 181, frame: 0)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        #expect(pixels[20 * 641 * 4 + 640 * 4 + 3] == 255)
        let signal = TestSignalScreenObject()
        signal.elements = ["frameRate": "2147483648", "name": "共通の信号"]
        #expect(signal.frameRate == 240)
        #expect(signal.elements["name"] == "共通の信号")
        signal.elements = ["frameRate": "-2147483649"]
        #expect(signal.frameRate == 1)
    }

    @Test func legacySceneAndInvalidRate()

 throws {
        let signal = try #require(ScreenObjectFactory().make(.init(type: "testSignal", id: "old", size: .init(width: 0, height: 0))) as? TestSignalScreenObject)
        #expect(signal.frameRate == 30)
        signal.elements = ["frameRate": "999"]
        #expect(signal.frameRate == 240)
        signal.elements = ["frameRate": "-3"]
        #expect(signal.frameRate == 1)
        #expect(signal.image(at: .invalid) != nil)
    }
}
