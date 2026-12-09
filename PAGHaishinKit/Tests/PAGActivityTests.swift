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
                if try await pixels(output.frames) != stillPaused {
                    changed = true
                    break
                }
            }
            #expect(changed, "Foregrounding must resume the same PAG instance, not leave a frozen frame")
        } catch {
            activity.setActive(true)
            await Task { @ScreenActor in
                mixer.screen.removeChild(layer)
                await layer.close()
            }.value
            await mixer.removeOutput(output)
            await mixer.stopRunning()
            throw error
        }
        await Task { @ScreenActor in
            mixer.screen.removeChild(layer)
            await layer.close()
        }.value
        await mixer.removeOutput(output)
        await mixer.stopRunning()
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

extension PAGActivityTests {
    @Test
    func inactiveInitialLoadingIsCancellation() async throws {
        let data = try fixture()
        let activity = PAGApplicationActivity.shared
        activity.setActive(false)
        defer { activity.setActive(true) }
        do {
            let unexpected = try await PAGScreenObject(data: data)
            await unexpected.close()
            Issue.record("Inactive loading must not produce a new PAG layer")
        } catch is CancellationError {
            // Documented lifecycle interruption, not invalid-file or decode failure.
        }
    }

    @Test
    func resumingLowFrameRatePlaybackDisplaysFrameZeroAgain() async throws {
        let data = try fixture()
        let decoder = try await Task.detached { try PAGDecoder(data: data, maxFrameRate: 1) }.value
        let mixer = MediaMixer(captureSessionMode: .manual)
        let output = PAGActivityOutput()
        await mixer.setVideoMixerSettings(.init(mode: .offscreen))
        let layer: PAGScreenObject
        do {
            try #require(decoder.framesPerSecond == 1 && decoder.frameCount >= 2)
            let first = try await decoder.frame(0)
            layer = await Task { @ScreenActor in
                mixer.screen.size = CGSize(width: 640, height: 360)
                mixer.screen.backgroundColor = CGColor(red: 0.2, green: 0.3, blue: 0.4, alpha: 1)
                let object = PAGScreenObject(decoder: decoder, firstFrame: first)
                try! mixer.screen.addChild(object)
                object.play()
                return object
            }.value
        } catch {
            await decoder.close()
            throw error
        }
        await mixer.addOutput(output)
        await mixer.startRunning()
        do {
            let frameZero = try await pixels(output.frames)
            try await Task.sleep(for: .seconds(1))
            await layer.pause()
            let paused = try await pixels(output.frames)
            #expect(paused != frameZero)
            await layer.play()
            let resumed = try await pixels(output.frames)
            #expect(resumed == frameZero, "Restarted 1-fps playback must show frame zero before the next second")
        } catch {
            await Task { @ScreenActor in
                mixer.screen.removeChild(layer)
                await layer.close()
            }.value
            await mixer.removeOutput(output)
            await mixer.stopRunning()
            throw error
        }
        await Task { @ScreenActor in
            mixer.screen.removeChild(layer)
            await layer.close()
        }.value
        await mixer.removeOutput(output)
        await mixer.stopRunning()
    }
}
