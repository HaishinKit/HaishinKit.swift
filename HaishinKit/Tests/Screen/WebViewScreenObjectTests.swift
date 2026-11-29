#if canImport(WebKit) && !os(tvOS)
import CoreImage
import Testing
@testable import HaishinKit

@ScreenActor
@Suite struct WebViewScreenObjectTests {
    @Test func sceneRoundTripAndUnknownMetadata() throws {
        let web = WebViewScreenObject(id: "web")
        web.elements = ["url": "https://example.com/overlay", "html": "<b>配信</b>", "frameRate": "12", "future": "retained"]
        web.size = CGSize(width: 640, height: 360)
        web.layoutMargin.left = 24
        let file = try SceneFile(snapshot: ScreenObjectSnapshotFactory().make(web))
        let decoded = try SceneFile(data: file.encoded())
        let restored = try #require(ScreenObjectFactory().make(decoded.snapshot) as? WebViewScreenObject)
        #expect(restored.elements == web.elements)
        #expect(restored.size == web.size)
        #expect(restored.layoutMargin.left == 24)
        #expect(decoded.resources.isEmpty)
        #expect(restored.isRunning)
        restored.stop()
        #expect(!restored.isRunning)
        #expect(restored.elements == web.elements)
    }

    @Test func limitsAndHiddenAncestors() throws {
        let web = WebViewScreenObject()
        web.frameRate = 100
        #expect(web.frameRate == 30)
        web.frameRate = 0
        #expect(web.frameRate == 1)
        let parent = ScreenObjectContainer()
        try parent.addChild(web)
        #expect(parent.shouldInvalidateLayout)
        let renderer = ScreenRendererByGPU(dynamicRangeMode: .sdr)
        parent.layout(renderer)
        parent.shouldInvalidateLayout = false
        parent.isVisible = false
        #expect(!web.shouldInvalidateLayout)
        parent.isVisible = true
        #expect(web.shouldInvalidateLayout)
        web.stop()
        #expect(web.shouldInvalidateLayout)
        parent.layout(renderer)
        #expect(!web.shouldInvalidateLayout)
        web.start()
        #expect(web.shouldInvalidateLayout)
        web.size = CGSize(width: 9000, height: 9000)
        web.layout(renderer)
        #expect(web.makeImage(renderer)?.extent.isEmpty == true)
        web.stop()
    }

    @Test func sharedSceneFixture() throws {
        let url = try #require(Bundle.module.url(forResource: "web_view", withExtension: "scene"))
        let scene = try SceneFile(data: Data(contentsOf: url))
        let web = try #require(ScreenObjectFactory().make(scene.snapshot)?.findById("web") as? WebViewScreenObject)
        #expect(web.html.contains("#ff0000"))
        #expect(web.frameRate == 10)
        #expect(web.size == CGSize(width: 320, height: 180))
        #expect(web.elements["name"] == "Web overlay")
    }

    @Test func rendersHTMLAndClearsStoppedImage() async throws {
        let web = WebViewScreenObject()
        web.html = "<html><body style='margin:0;background:#ff0000;width:100vw;height:100vh'></body></html>"
        web.size = CGSize(width: 64, height: 64)
        let parent = ScreenObjectContainer()
        try parent.addChild(web)
        let renderer = ScreenRendererByGPU(dynamicRangeMode: .sdr)
        let context = CIContext()
        var red = false
        for _ in 0..<60 {
            parent.layout(renderer)
            _ = web.makeImage(renderer)
            await web.waitForPendingImage()
            if let image = web.makeImage(renderer), !image.extent.isEmpty {
                var pixel = [UInt8](repeating: 0, count: 4)
                context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 32, y: 32, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
                if pixel[0] > 240 && pixel[1] < 10 && pixel[2] < 10 { red = true; break }
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        web.stop()
        #expect(red)
        #expect(web.snapshotPixelSize == .zero)
        parent.layout(renderer)
        #expect(!web.shouldInvalidateLayout)
        let cached = Mirror(reflecting: renderer).children.first { $0.label == "images" }?.value as? [ScreenObject: CIImage]
        #expect(cached?[web]?.extent.isEmpty == true)
        #expect(web.makeImage(renderer)?.extent.isEmpty == true)
    }

    @Test func updatesScriptedPages() async throws {
        let web = WebViewScreenObject()
        web.html = "<html><body style='margin:0;background:#0000ff'><script>setTimeout(()=>document.body.style.background='#ff0000',100)</script></body></html>"
        web.size = CGSize(width: 64, height: 64)
        let renderer = ScreenRendererByGPU(dynamicRangeMode: .sdr)
        let context = CIContext()
        var updated = false
        for _ in 0..<60 {
            web.layout(renderer)
            _ = web.makeImage(renderer)
            await web.waitForPendingImage()
            #expect(web.snapshotPixelSize.width <= 64 && web.snapshotPixelSize.height <= 64)
            if let image = web.makeImage(renderer), !image.extent.isEmpty {
                var pixel = [UInt8](repeating: 0, count: 4)
                context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 32, y: 32, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
                if pixel[0] > 240 && pixel[1] < 10 && pixel[2] < 10 { updated = true; break }
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        web.stop()
        #expect(updated)
    }

    @Test func stopCancelsQueuedPageCreation() async {
        let web = WebViewScreenObject()
        web.html = "<html><body>stopped</body></html>"
        web.size = CGSize(width: 64, height: 64)
        let renderer = ScreenRendererByGPU(dynamicRangeMode: .sdr)
        web.layout(renderer)
        #expect(!web.hasBrowser)
        web.stop()
        await web.waitForPendingImage()
        #expect(!web.hasBrowser)
        #expect(web.snapshotPixelSize == .zero)
        #expect(!web.isRunning)
    }
}
#endif
