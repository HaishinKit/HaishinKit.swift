import Foundation
import Testing

@testable import HaishinKit

@Suite struct DisplayLinkTests {
    @Test(.timeLimit(.minutes(1)))
    func slowSubscriberReceivesOnlyTheLatestTickAndAllElapsedTime() async throws {
        let choreographer = DisplayLinkChoreographer()
        var frames = choreographer.updateFrames.makeAsyncIterator()
        choreographer.update(timestamp: 2, targetTimestamp: 2.25)
        let first = try #require(await frames.next())
        #expect(first.elapsed == 0)
        #expect(first.previousTargetTimestamp == nil)
        choreographer.update(timestamp: 2.25, targetTimestamp: 2.75)
        choreographer.update(timestamp: 2.75, targetTimestamp: 3)
        choreographer.update(timestamp: 3, targetTimestamp: 3.125)
        var restarted = choreographer.updateFrames.makeAsyncIterator()
        let latest = try #require(await frames.next())
        #expect(latest.timestamp == 3)
        #expect(latest.targetTimestamp == 3.125)
        #expect(latest.elapsed == 1)
        #expect(latest.previousTargetTimestamp == 3)
        #expect(await frames.next() == nil)
        choreographer.update(timestamp: 10, targetTimestamp: 10.125)
        let next = try #require(await restarted.next())
        #expect(next.elapsed == 0)
        #expect(next.previousTargetTimestamp == nil)
    }

    #if os(macOS)
    @MainActor @Test(.enabled(if: !TestEnvironment.isCI))
    func defaultFrameRateAdvancesPlaybackClock() async {
        let choreographer = DisplayLinkChoreographer()
        let frames = choreographer.updateFrames
        choreographer.startRunning()
        defer { choreographer.stopRunning() }
        let timeout = Task { @MainActor in
            try await Task.sleep(for: .seconds(2))
            choreographer.stopRunning()
        }
        defer { timeout.cancel() }
        var receivedFrame = false
        for await frame in frames {
            receivedFrame = true
            #expect(frame.targetTimestamp > frame.timestamp)
            break
        }
        #expect(receivedFrame)
    }
    #endif
}
