import Foundation
import HaishinKit
import Testing
@testable import RTCHaishinKit

@Suite struct RTCStatisticsTests {
    @Test func temporaryDisconnectKeepsTheAttemptWithoutStartingAnotherPoll() throws {
        let source = StreamSessionEventSource()
        let attempt = source.begin()
        source.recordPeerState(.connected, mode: .publish, attempt: attempt, timestamp: 1)
        let started = try #require(source.latestEvent)
        #expect(started.name == "publish_started")
        source.recordPeerState(.disconnected, mode: .publish, attempt: attempt, timestamp: 2)
        #expect(source.attemptId == attempt)
        source.recordPeerState(.connected, mode: .publish, attempt: attempt, timestamp: 3)
        #expect(source.latestEvent == started)
        source.recordPeerState(.failed, mode: .publish, attempt: attempt, timestamp: 4)
        #expect(source.attemptId == nil)
        #expect(source.latestEvent?.name == "session_closed")
    }

    @Test func countsRTPAndIgnoresOtherSSRCLossReports() throws {
        let counter = RTCStatisticsCounter(time: 0)
        let packet = Data([0x80, 98, 0, 1, 0, 0, 0, 1, 0x12, 0x34, 0x56, 0x78, 9])
        counter.record(packet, outgoing: true, video: true)
        counter.record(packet, outgoing: false, video: true)
        let other = Data([0x81, 201, 0, 7, 0, 0, 0, 1, 9, 9, 9, 9, 32, 255, 255, 254, 0, 0, 0, 1, 0, 0, 3, 132, 0, 0, 0, 0, 0, 0, 0, 0])
        counter.feedback(other, now: 100_000_000)
        #expect(counter.snapshot(resetInterval: false, now: 200_000_000)?.videoPacketsLost == nil)
        var report = other
        report.replaceSubrange(8..<12, with: [0x12, 0x34, 0x56, 0x78])
        counter.feedback(report, now: 100_000_000)
        let value = try #require(counter.snapshot(resetInterval: true, now: 400_000_000))
        #expect(value.totalBytesSent == 13)
        #expect(value.totalBytesReceived == 13)
        #expect(value.totalPacketsSent == 1)
        #expect(value.sendBitrate == 260)
        #expect(value.videoPacketsLost == -2)
        #expect(value.videoPacketLossFraction == 0.125)
        #expect(value.videoJitterMillis == 10)
        #expect(value.receiverReportAgeMillis == 300)
        #expect(value.roundTripTimeMillis == nil)
    }

    @Test func feedbackIsBoundedAndRembRetainsItsAgeAcrossResets() throws {
        let counter = RTCStatisticsCounter(time: 0)
        counter.record(Data([0x80, 98, 0, 1, 0, 0, 0, 1, 0x12, 0x34, 0x56, 0x78]), outgoing: true, video: true)
        let remb = Data([0x8f, 206, 0, 5, 0, 0, 0, 1, 0, 0, 0, 0, 0x52, 0x45, 0x4d, 0x42, 1, 3, 13, 64, 0x12, 0x34, 0x56, 0x78])
        counter.feedback(remb.dropLast(), now: 10_000_000)
        #expect(counter.snapshot(resetInterval: false, now: 20_000_000)?.estimatedAvailableBitrate == nil)
        counter.feedback(remb, now: 100_000_000)
        #expect(counter.snapshot(resetInterval: true, now: 200_000_000)?.estimatedAvailableBitrate == 200_000)
        let value = try #require(counter.snapshot(resetInterval: true, now: 600_000_000))
        #expect(value.estimatedAvailableBitrateAgeMillis == 500)
        #expect(value.totalPacketsSent == 1)
        #expect(value.sendBitrate == 0)
        #expect(value.queuedSendBytes == nil)
    }
}
