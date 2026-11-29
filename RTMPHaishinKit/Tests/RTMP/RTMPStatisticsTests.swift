import Testing
@testable import RTMPHaishinKit

@Suite struct RTMPStatisticsTests {
    @Test func acknowledgementsFollowReceiveWindowsWithoutAPollingTimer() {
        var tracker = RTMPAcknowledgementTracker()
        #expect(tracker.receive(total: 99, window: 100) == nil)
        let first = tracker.receive(total: 250, window: 100)
        #expect(first?.sequence == 250)
        #expect(first?.first == true)
        #expect(tracker.receive(total: 300, window: 100) == nil)
        #expect(tracker.receive(total: 350, window: 100)?.first == false)
        #expect(tracker.receive(total: 351, window: 0) == nil)
        #expect(tracker.receive(total: 1, window: 100) == nil)
        #expect(tracker.receive(total: 4_294_967_400, window: 100)?.sequence == 104)
    }

    @Test func legacyReceiveRatesUseMeasuredTimeAndResetSafely() {
        var info = RTMPStreamInfo()
        info.byteCount = 100
        info.update(time: 1_000_000_000)
        #expect(info.currentBytesPerSecond == 0)
        info.byteCount = 1100
        info.update(time: 3_000_000_000)
        #expect(info.currentBytesPerSecond == 500)
        info.clear()
        info.byteCount = 100
        info.update(time: 4_000_000_000)
        #expect(info.currentBytesPerSecond == 0)
    }
}
