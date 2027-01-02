import Foundation

/// Caller-driven legacy strategy measurements. No background task is created.
package final actor NetworkMonitor {
    package enum Error: Swift.Error { case invalidState }
    private weak var reporter: (any NetworkTransportReporter)?
    private var sampler = StreamStatisticsSampler()
    private var previousQueueBytesOut: [Int] = []
    private var lastReport: NetworkTransportReport?

    package init(_ reporter: some NetworkTransportReporter) { self.reporter = reporter }

    /// A peek leaves rate and congestion baselines unchanged and dispatches nothing.
    package func collect(resetInterval: Bool) async throws -> NetworkMonitorEvent? {
        guard let report = try await reporter?.makeNetworkTransportReport(resetInterval: resetInterval) else { throw Error.invalidState }
        if let previous = lastReport {
            guard report.timestampNanos > previous.timestampNanos else { return nil }
            if report.totalBytesOut < previous.totalBytesOut || report.totalBytesIn < previous.totalBytesIn {
                previousQueueBytesOut.removeAll()
            }
        }
        lastReport = report
        guard let value = sampler.sample(sent: Int64(report.totalBytesOut), received: Int64(report.totalBytesIn),
            queued: Int64(report.queueBytesOut), layer: "legacy_transport", resetInterval: resetInterval, time: report.timestampNanos) else { return nil }
        let event = NetworkMonitorReport(totalBytesIn: report.totalBytesIn, totalBytesOut: report.totalBytesOut,
            currentQueueBytesOut: report.queueBytesOut,
            currentBytesInPerSecond: Int(clamping: Int64(min(Double(Int64.max).nextDown, value.receiveBitrate / 8))),
            currentBytesOutPerSecond: Int(clamping: Int64(min(Double(Int64.max).nextDown, value.sendBitrate / 8))))
        let congested = previousQueueBytesOut.count == 2 &&
            previousQueueBytesOut[0] < previousQueueBytesOut[1] &&
            previousQueueBytesOut[1] < report.queueBytesOut
        if resetInterval {
            previousQueueBytesOut.append(report.queueBytesOut)
            if previousQueueBytesOut.count > 2 { previousQueueBytesOut.removeFirst() }
        }
        return congested ? .publishInsufficientBWOccured(report: event) : .status(report: event)
    }
}
