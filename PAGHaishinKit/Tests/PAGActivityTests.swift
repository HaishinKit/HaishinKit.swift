import AVFoundation
import CoreGraphics
import Foundation
import HaishinKit
import Testing
@testable import PAGHaishinKit

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PAG_TEST_FIXTURE"] != nil))
struct PAGActivityTests {
    private func fixture() throws -> Data {
        let path = try #require(ProcessInfo.processInfo.environment["PAG_TEST_FIXTURE"])
        return try Data(contentsOf: URL(fileURLWithPath: path))
    }

    @Test
    func testInactiveReadRetainsTheDecoderForForegroundRetry() async throws {
        let data = try fixture()
        let activity = PAGApplicationActivity.shared
        defer { activity.setActive(true) }
        let decoder = try await Task.detached { try PAGDecoder(data: data) }.value
        activity.setActive(false)
        do {
            _ = try await decoder.frame(0)
            Issue.record("Inactive native reads must be suspended")
        } catch is CancellationError {
            // A lifecycle interruption must not destroy a successfully loaded decoder.
        } catch {
            activity.setActive(true)
            await decoder.close()
            throw error
        }
        activity.setActive(true)
        do {
            let frame = try await decoder.frame(0)
            #expect(frame.width > 0)
        } catch {
            await decoder.close()
            throw error
        }
        await decoder.close()
    }

    @Test
    func testPlaybackFreezesWhileInactiveAndResumesWithoutReloading() async throws {
        let data = try fixture()
        let activity = PAGApplicationActivity.shared
        defer { activity.setActive(true) }
        let mixer = MediaMixer(captureSessionMode: .manual)
        let output = PAGActivityOutput()
        await mixer.setVideoMixerSettings(.init(mode: .offscreen))
        let layer = try await Task { @ScreenActor in
            mixer.screen.size = CGSize(width: 640, height: 360)
            mixer.screen.backgroundColor = CGColor(red: 0.2, green: 0.3, blue: 0.4, alpha: 1)
            let layer = try await PAGScreenObject(data: data)
            try mixer.screen.addChild(layer)
            layer.play()
            return layer
        }.value
        await mixer.addOutput(output)
        await mixer.startRunning()
        do {
            _ = try await pixels(output.frames)
            activity.setActive(false)
            let paused = try await pixels(output.frames)
            let stillPaused = try await pixels(output.frames)
            #expect(paused == stillPaused)
            activity.setActive(true)
            var changed = false
            for _ in 0..<4 {
                if try await pixels(output.frames) != stillPaused { changed = true; break }
            }
            #expect(changed, "Foregrounding must resume the same PAG instance, not leave a frozen frame")
        } catch {
            activity.setActive(true)
            await Task { @ScreenActor in mixer.screen.removeChild(layer); await layer.close() }.value
            await mixer.removeOutput(output)
            await mixer.stopRunning()
            throw error
        }
        await Task { @ScreenActor in mixer.screen.removeChild(layer); await layer.close() }.value
        await mixer.removeOutput(output)
        await mixer.stopRunning()
    }

    private func pixels(_ frames: AsyncStream<CGImage>) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { try await Task.sleep(for: .seconds(8)); throw CocoaError(.fileReadUnknown) }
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
