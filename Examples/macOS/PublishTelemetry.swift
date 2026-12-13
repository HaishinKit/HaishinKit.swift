import HaishinKit
import SwiftUI
import Charts
import VideoToolbox

enum OutputResolution: String, CaseIterable, Identifiable {
    case sd480 = "854 × 480"
    case hd720 = "1280 × 720"
    case hd1080 = "1920 × 1080"
    var id: Self { self }
    var size: CGSize {
        switch self {
        case .sd480: return CGSize(width: 854, height: 480)
        case .hd720: return CGSize(width: 1280, height: 720)
        case .hd1080: return CGSize(width: 1920, height: 1080)
        }
    }
}

enum OutputVideoCodec: String, CaseIterable, Identifiable {
    case h264 = "H.264"
    case hevc = "HEVC"
    case hevcMain10 = "HEVC Main10 (HDR)"
    case av1 = "AV1 (AOM)"
    case vp8 = "VP8 (VPX)"
    case vp9 = "VP9 (VPX)"
    var id: Self { self }
    var profileLevel: String {
        switch self {
        case .h264, .av1, .vp8, .vp9: return kVTProfileLevel_H264_Main_AutoLevel as String
        case .hevc: return kVTProfileLevel_HEVC_Main_AutoLevel as String
        case .hevcMain10: return kVTProfileLevel_HEVC_Main10_AutoLevel as String
        }
    }

    var softwareCodec: SampleSoftwareVideoCodec {
        switch self {
        case .av1: return .av1
        case .vp8: return .vp8
        case .vp9: return .vp9
        default: return .system
        }
    }

    var dynamicRangeMode: DynamicRangeMode {
        self == .hevcMain10 ? .hdr : .sdr
    }
}

/// Observes network reports without changing the user's encoder settings.
actor PublishTelemetry: StreamBitRateStrategy {
    nonisolated let mamimumVideoBitRate = 0
    nonisolated let mamimumAudioBitRate = 0
    private(set) var report: NetworkMonitorReport?
    private var observedAt: TimeInterval?
    func snapshot() -> (NetworkMonitorReport?, TimeInterval?) { (report, observedAt) }

    func adjustBitrate(_ event: NetworkMonitorEvent, stream: some StreamConvertible) async {
        switch event {
        case .status(let report), .publishInsufficientBWOccured(let report): self.report = report; observedAt = ProcessInfo.processInfo.systemUptime
        case .reset: report = nil; observedAt = nil
        }
    }
}

struct PublishMetricsPanel: View {
    @ObservedObject var model: PublishViewModel
    var body: some View {
        HStack {
            Text(String(localized: "Active outputs"))
            Spacer()
            Text("\(model.destinations.filter { $0.state == .open }.count) / \(model.destinations.count)")
                .monospacedDigit()
        }.padding(16).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}


/// UI-only, bounded history of the selected output's sender reports. Nil splits the line.
struct PublishChartHistory {
    struct Point: Identifiable {
        let id: Int
        let time: Date
        let mbps: Double?
        let segment: Int
    }
    private(set) var points = [Point]()
    private var sequence = 0
    private var segment = 0
    mutating func append(time: Date, mbps: Double?) {
        let valid = mbps.flatMap {$0.isFinite && $0 >= 0 ? $0 : nil}
        if valid == nil {segment += 1}
        points.append(Point(id:sequence,time:time,mbps:valid,segment:segment));sequence += 1
        points.removeAll {$0.time < time.addingTimeInterval(-60)}
        if points.count > 61 {points.removeFirst(points.count-61)}
    }
}

/// Each live output keeps one bounded, UI-only history; no additional SDK subscription.
struct PublishOutputSparkline: View {
    @ObservedObject var destination: PublishDestination
    @State private var history = PublishChartHistory()

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.caption.monospacedDigit().weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Chart(history.points) { point in
                if let mbps = point.mbps {
                    LineMark(x: .value("Time", point.time), y: .value("Mbps", mbps), series: .value("Segment", point.segment))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .chartXScale(domain: Date().addingTimeInterval(-60)...Date())
            .chartYScale(domain: .automatic(includesZero: true))
            .chartXAxis(.hidden).chartYAxis(.hidden).chartLegend(.hidden)
            .frame(height: 38)
            .accessibilityLabel(String(localized: "Measured send bitrate"))
            .accessibilityValue(value)
        }
        .help(String(localized: "One output · last 60 seconds · Mbps") + " · " + String(localized: "These are sender measurements, not viewer playback."))
        .task {
            while !Task.isCancelled {
                let rate = destination.state == .open && destination.networkReportObservedAt.map({ ProcessInfo.processInfo.systemUptime - $0 <= 2.5 }) == true
                    ? destination.networkReport.map { Double($0.currentBytesOutPerSecond) * 8 / 1_000_000 } : nil
                history.append(time: Date(), mbps: rate)
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }
    private var value: String {
        guard let rate = history.points.last?.mbps else { return String(localized: "No measurement yet") }
        return rate.formatted(.number.precision(.fractionLength(2))) + " Mbps"
    }
}
