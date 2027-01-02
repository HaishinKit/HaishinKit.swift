import Foundation
import Testing
@testable import HaishinKit

@Suite struct NetworkMonitorTests {
    @Test func onlyExplicitCollectionReadsTheTransportAndUsesActualTime() async throws {
        let reporter = ReportSource()
        let monitor = NetworkMonitor(reporter)
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(await reporter.reads == 0)
        await reporter.set(sent: 100, queued: 0, time: 1_000_000_000)
        #expect(try await monitor.collect(resetInterval: true) == nil)
        await reporter.set(sent: 600, queued: 10, time: 3_000_000_000)
        let peek = try #require(try await monitor.collect(resetInterval: false))
        if case .status(let report) = peek { #expect(report.currentBytesOutPerSecond == 250) }
        else { Issue.record("Peek must not add a congestion sample") }
        await reporter.set(sent: 1100, queued: 10, time: 5_000_000_000)
        let first = try #require(try await monitor.collect(resetInterval: true))
        if case .status(let report) = first { #expect(report.currentBytesOutPerSecond == 250) }
        else { Issue.record("Expected status") }
        await reporter.set(sent: 1600, queued: 20, time: 7_000_000_000)
        _ = try await monitor.collect(resetInterval: true)
        await reporter.set(sent: 1800, queued: 30, time: 8_000_000_000)
        let rising = try #require(try await monitor.collect(resetInterval: false))
        if case .publishInsufficientBWOccured = rising {} else { Issue.record("Peek must include the current queue") }
        await reporter.set(sent: 2100, queued: 30, time: 9_000_000_000)
        let congested = try #require(try await monitor.collect(resetInterval: true))
        if case .publishInsufficientBWOccured = congested {} else { Issue.record("Expected three rising queue samples") }
        await reporter.set(sent: 2200, queued: 0, time: 9_500_000_000)
        let drained = try #require(try await monitor.collect(resetInterval: false))
        if case .status = drained {} else { Issue.record("An empty queue is no longer congested") }
        await reporter.set(sent: 1, queued: 0, time: 10_000_000_000)
        #expect(try await monitor.collect(resetInterval: false) == nil)
    }
}

private actor ReportSource: NetworkTransportReporter {
    private var value = NetworkTransportReport(queueBytesOut: 0, totalBytesIn: 0, totalBytesOut: 0, timestampNanos: 0)
    private(set) var reads = 0
    func set(sent: Int, queued: Int, time: Int64) { value = .init(queueBytesOut: queued, totalBytesIn: 0, totalBytesOut: sent, timestampNanos: time) }
    func makeNetworkMonitor() -> NetworkMonitor { NetworkMonitor(self) }
    func makeNetworkTransportReport(resetInterval: Bool) -> NetworkTransportReport { reads += 1; return value }
}
