import Foundation
import Testing
@testable import HaishinKit

@Suite struct StreamSessionStatisticsTests {
    @Test func intervalsUseActualMonotonicTimeAndNeverSubtractAcrossReset() throws {
        var sampler = StreamStatisticsSampler()
        sampler.reset(time: 1_000_000_000)
        #expect(sampler.sample(sent: 100, received: 20, queued: nil, layer: "test", resetInterval: true, time: 1_000_000_000) == nil)
        let firstValue = sampler.sample(sent: 1000, received: 100, queued: 10, layer: "test", resetInterval: false, time: 3_000_000_000)
        let first = try #require(firstValue)
        #expect(first.sendBitrate == 4000)
        #expect(first.receiveBitrate == 400)
        #expect(sampler.sample(sent: 2000, received: 200, queued: 0, layer: "test", resetInterval: true, time: 5_000_000_000)?.sendBitrate == 4000)
        #expect(sampler.sample(sent: 10, received: 0, queued: 0, layer: "test", resetInterval: false, time: 6_000_000_000) == nil)
        #expect(sampler.sample(sent: 110, received: 10, queued: 0, layer: "test", resetInterval: true, time: 8_000_000_000)?.sendBitrate == 400)
    }

    @Test func encoderGenerationsRejectLateCallbacksAndFirstRateIsUnknown() throws {
        let counter = EncodedMediaCounter()
        var sampler = EncodingStatisticsSampler()
        let first = counter.start()
        counter.record(bytes: 100, generation: first)
        #expect(sampler.sample("video", value: counter.snapshot, reset: true, time: 1_000_000_000)?.bitrate == nil)
        counter.record(bytes: 1000, generation: first)
        let measuredValue = sampler.sample("video", value: counter.snapshot, reset: true, time: 3_000_000_000)
        let measured = try #require(measuredValue)
        #expect(measured.bitrate == 4000)
        #expect(measured.outputsPerSecond == 0.5)
        let second = counter.start()
        counter.record(bytes: 9000, generation: first)
        counter.record(bytes: 10, generation: second)
        #expect(counter.snapshot?.totalBytes == 10)
        #expect(sampler.sample("video", value: counter.snapshot, reset: false, time: 4_000_000_000)?.bitrate == nil)
        #expect(sampler.sample("video", value: counter.snapshot, reset: true, time: 5_000_000_000)?.bitrate == 0)
        counter.stop()
        #expect(counter.snapshot == nil)
    }

    @Test func delayedSnapshotsDoNotMoveTheMeasurementBaselineBackwards() {
        var sampler = StreamStatisticsSampler()
        sampler.reset(time: 1_000_000_000)
        #expect(sampler.sample(sent: 200, received: 100, queued: nil, layer: "test", resetInterval: true, time: 3_000_000_000)?.sendBitrate == 800)
        #expect(sampler.sample(sent: 10, received: 5, queued: nil, layer: "test", resetInterval: true, time: 2_000_000_000) == nil)
        #expect(sampler.sample(sent: 400, received: 200, queued: nil, layer: "test", resetInterval: true, time: 5_000_000_000)?.sendBitrate == 800)
    }

    @Test func legacySessionConformanceRemainsSufficient() async {
        let session: any StreamSession = LegacySession(uri: URL(string: "rtmp://localhost/live")!, mode: .publish, configuration: nil)
        #expect(await session.getStatistics(resetInterval: false) == nil)
        var iterator = await session.events().makeAsyncIterator()
        #expect(await iterator.next() == nil)
    }

    @Test func swiftOptionalMeasurementsCanBeOmittedByCodable() throws {
        let json = Data(#"{"timestampNanos":1,"totalBytesSent":2,"totalBytesReceived":3,"sendBitrate":4.5,"receiveBitrate":0,"encoding":{"configuredVideoBitrate":1000,"configuredAudioBitrate":128,"encoderVideoTargetBitrate":800,"video":{"generation":1,"totalBytes":10,"totalOutputBuffers":1}}}"#.utf8)
        let value = try JSONDecoder().decode(StreamSessionStatistics.self, from: json)
        #expect(value.queuedSendBytes == nil)
        #expect(value.encoding?.audio == nil)
        #expect(value.encoding?.video?.bitrate == nil)
    }
}

private actor LegacySession: StreamSession {
    var connected: Bool { false }
    var readyState: AsyncStream<StreamSessionReadyState> { AsyncStream { $0.finish() } }
    var stream: any StreamConvertible { fatalError("Not used by unsupported statistics access") }
    init(uri: URL, mode: StreamSessionMode, configuration: (any StreamSessionConfiguration)?) {}
    func setMaxRetryCount(_ maxRetryCount: Int) {}
    func connect(_ disconnected: @Sendable @escaping () -> Void) async throws {}
    func close() async throws {}
}
