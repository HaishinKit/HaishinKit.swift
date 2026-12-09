import AVFoundation
import CoreGraphics
import Foundation
import HaishinKit
import Testing

@MainActor
enum PagPreviewTestHooks {
    static var holdRead = false, readWaiting = false
    static var holdRelease = false, releaseWaiting = false
    private static var read: CheckedContinuation<Void, Never>?
    private static var release: CheckedContinuation<Void, Never>?
    static func beforeRead() async {
        if holdRead {
            readWaiting = true
            await withCheckedContinuation { read = $0 }
            readWaiting = false
        }
    }
    static func beforeRelease() async {
        if holdRelease {
            releaseWaiting = true
            await withCheckedContinuation { release = $0 }
            releaseWaiting = false
        }
    }
    static func resume() {
        holdRead = false
        holdRelease = false
        read?.resume()
        read = nil
        release?.resume()
        release = nil
    }
}

// The actual iOS PAG controller is compiled with the macOS backend; these are not iOS UI tests.
@Suite(.serialized)
@MainActor
struct MacPagPreviewTests {
    private func withController(_ action: (PagPreviewTestController, MediaMixer, URL) async throws -> Void) async throws {
        let fixture = try #require(ProcessInfo.processInfo.environment["PAG_TEST_FIXTURE"])
        let mixer = MediaMixer(captureSessionMode: .manual)
        let controller = await Task { @ScreenActor in PagPreviewTestController(mixer: mixer) }.value
        defer { PagPreviewTestHooks.resume() }
        do { try await action(controller, mixer, URL(fileURLWithPath: fixture)) } catch {
            PagPreviewTestHooks.resume()
            await controller.clear()
            await mixer.stopRunning()
            throw error
        }
        await controller.clear()
        await mixer.stopRunning()
    }

    @Test
    func emptyFileReportsInvalidDataRatherThanCapacity() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("pag")
        try Data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            _ = try SamplePAGFile.read(url)
            Issue.record("An empty PAG must be rejected")
        } catch let error as CocoaError {
            #expect(error.code == .fileReadCorruptFile)
        }
    }

    @Test
    func replacementRetainsItsPositionAmongOtherLayers() async throws {
        try await withController { controller, mixer, fixture in
            try await Task { @ScreenActor in
                try mixer.screen.addChild(TextScreenObject(id: "behind-pag"))
            }.value
            let id = try await controller.load(fixture)
            let before = try await Task { @ScreenActor in
                try mixer.screen.addChild(TextScreenObject(id: "in-front-of-pag"))
                return ScreenObjectSnapshotFactory().make(mixer.screen).children.map(\.id)
            }.value
            _ = try await controller.load(fixture, replacing: id)
            let after = await Task { @ScreenActor in ScreenObjectSnapshotFactory().make(mixer.screen).children.map(\.id) }.value
            #expect(after == before)
        }
    }

    @Test
    func insertionCentersAtTheTapAndClipsToTheScreen() async throws {
        try await withController { controller, mixer, fixture in
            await Task { @ScreenActor in mixer.screen.size = CGSize(width: 640, height: 360) }.value
            for point in [CGPoint(x: 638, y: 358), CGPoint(x: 320, y: 180)] {
                let id = try await controller.load(fixture, at: point)
                let geometry = await Task { @ScreenActor in
                    let object = mixer.screen.findById(id)!
                    return (object.size, CGPoint(x: object.layoutMargin.left, y: object.layoutMargin.top))
                }.value
                let (size, origin) = geometry
                #expect(size.width > 0 && size.height > 0)
                #expect(origin.x >= 0 && origin.y >= 0)
                #expect(origin.x + size.width <= 640 && origin.y + size.height <= 360)
                if point == CGPoint(x: 320, y: 180) {
                    #expect(origin.x + size.width / 2 == point.x)
                    #expect(origin.y + size.height / 2 == point.y)
                }
            }
        }
    }

    @Test
    func deletingTheTargetDuringLoadingCancelsReplacement() async throws {
        try await withController { controller, mixer, fixture in
            let id = try await controller.load(fixture)
            PagPreviewTestHooks.holdRead = true
            let replacement = Task { try await controller.load(fixture, replacing: id) }
            try await SampleMcpModelHooks.wait { PagPreviewTestHooks.readWaiting }
            await controller.remove(id)
            PagPreviewTestHooks.resume()
            do {
                _ = try await replacement.value
                Issue.record("A deleted replacement target must not become an add")
            } catch is CancellationError {}
            let present = await Task { @ScreenActor in mixer.screen.findById(id) != nil }.value
            #expect(!present)
        }
    }

    @Test
    func deletionAfterReplacementCommitStillRemovesTheSameSlot() async throws {
        try await withController { controller, mixer, fixture in
            let id = try await controller.load(fixture)
            PagPreviewTestHooks.holdRelease = true
            let replacement = Task { try await controller.load(fixture, replacing: id) }
            try await SampleMcpModelHooks.wait { PagPreviewTestHooks.releaseWaiting }
            await controller.remove(id)
            PagPreviewTestHooks.resume()
            _ = try? await replacement.value
            let types = await Task { @ScreenActor in ScreenObjectSnapshotFactory().make(mixer.screen).children.map(\.type) }.value
            #expect(!types.contains("pag"))
        }
    }

    @Test
    func inactivationDuringOldReleaseCannotBeUndoneByLatePlay() async throws {
        try await withController { controller, mixer, fixture in
            let output = PAGActivityOutput()
            await mixer.setVideoMixerSettings(.init(mode: .offscreen))
            await Task { @ScreenActor in
                mixer.screen.size = CGSize(width: 640, height: 360)
                mixer.screen.backgroundColor = CGColor(red: 0.2, green: 0.3, blue: 0.4, alpha: 1)
            }.value
            let id = try await controller.load(fixture)
            await mixer.addOutput(output)
            await mixer.startRunning()
            PagPreviewTestHooks.holdRelease = true
            let replacement = Task { try await controller.load(fixture, replacing: id) }
            try await SampleMcpModelHooks.wait { PagPreviewTestHooks.releaseWaiting }
            await controller.active(false)
            let paused = try await pixels(output.frames)
            PagPreviewTestHooks.resume()
            _ = try await replacement.value
            let afterRelease = try await pixels(output.frames)
            #expect(afterRelease == paused)
            await mixer.removeOutput(output)
        }
    }

    private func pixels(_ frames: AsyncStream<CGImage>) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try await Task.sleep(for: .seconds(8))
                throw CocoaError(.fileReadUnknown)
            }
            group.addTask {
                var count = 0
                for await frame in frames {
                    count += 1
                    if count == 4, let data = frame.dataProvider?.data { return data as Data }
                }
                throw CocoaError(.fileReadUnknown)
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
}
