import AVFoundation
import Foundation
import Darwin
import HaishinKit
import MCP
import MCPHaishinKit
import RTCHaishinKit
import SwiftUI

/// Application adapter for the visible sample. It never creates a separate streaming harness.
@MainActor
final class SampleMcpController: ObservableObject {
    let publish = PublishViewModel()
    let playback = PlaybackViewModel()
    @Published private(set) var endpoint = ""
    @Published private(set) var token = ""
    @Published private(set) var issue: String?
    var navigate: ((ContentView.Tab) -> Void)?
    var selected: ContentView.Tab = .playback
    private var preference: PreferenceViewModel?
    private var server: McpServer?
    private var revision = 0
    private var starting = false
    private var operating = false
    private var schemas: [String: ([String:Value], [String])] = [:]

    func stop() async { revision += 1; await server?.stop(); server = nil; endpoint = ""; token = ""; navigate = nil }

    func start(preference: PreferenceViewModel) async {
        self.preference = preference
        guard server == nil, !starting else { return }
        let operation = revision
        starting = true; defer { starting = false }
        do {
            let configuration = try McpServer.Configuration(port: 18081)
            let server = McpServer(configuration: configuration)
            let tools: [(String,String,[String:Value],[String])] = [
                ("hello_swift", "Check the Swift sample MCP connection", [:], []),
                ("capture_frame", "Capture the visible sample composition", ["maxWidth": integer(32,1920), "quality": integer(1,100)], []),
                ("sample_open_stream", "Open the stopped Publish or Playback screen; poll status before starting", ["mode": choice(["publish","playback"])], ["mode"]),
                ("sample_configure_stream", "Configure the stopped screen. Credentials remain in memory and are omitted from status", ["url": string(), "streamName": string(), "whepURL": string(), "iceServers": .object(["type": .string("array"), "items": string()]), "bearerToken": string()], ["url"]),
                ("sample_set_source", "Select camera or test_signal on the stopped publisher", ["source": choice(["camera","test_signal"])], ["source"]),
                ("sample_start_stream", "Start the first listed publish output, or the visible playback stream, with its current codec settings", [:], []),
                ("sample_stop_stream", "Stop the first listed publish output, or the visible playback stream", [:], []),
                ("sample_stream_status", "Read redacted sample state; connection is not proof of media delivery", [:], []),
                ("sample_set_playback_enhancement", "Toggle display-only 2x super resolution on the Playback screen", ["mode": choice(["normal", "super_resolution"])], ["mode"]),
                ("sample_measure_playback", "Opt-in paced-output video and PCM metrics; not physical output or pre-scheduling decoder observations", ["action": choice(["start","reset","snapshot","stop"])], ["action"]),
                ("sample_record_signal", "Record the selected generated signal using the signal recorder", ["action": choice(["start","stop","status"])], ["action"]),
                ("sample_read_signal_recording", "Read only the finalized generated MP4 in bounded chunks", ["offset": integer(0,Int.max), "length": integer(1,65536)], [])
            ]
            for (name, description, properties, required) in tools {
                schemas[name] = (properties, required)
                try await server.addTool(Tool(name: name, description: description, inputSchema: .object([
                    "type": .string("object"), "properties": .object(properties), "required": .array(required.map(Value.string)), "additionalProperties": .bool(false)
                ]))) { [weak self] arguments in
                    guard let self else { throw MCPError.internalError("Sample closed") }
                    return try await self.call(name, arguments)
                }
            }
            guard revision == operation else { return }
            try await server.start()
            guard revision == operation else { await server.stop(); return }
            self.server = server; endpoint = server.endpoint.absoluteString; token = configuration.bearerToken; issue = nil
            // Optional local test automation export. Never log a credential or enable export without this explicit launch argument.
            if let index = CommandLine.arguments.firstIndex(of: "--mcp-config"), CommandLine.arguments.indices.contains(index+1) {
                let url = URL(fileURLWithPath: CommandLine.arguments[index+1])
                let data = try JSONSerialization.data(withJSONObject: ["endpoint": endpoint, "bearerToken": token, "hostHeader": "127.0.0.1:18081"])
                try Self.writePrivateConfiguration(data, to: url)
            }
        } catch { issue = String(localized: "Could not start local MCP server") }
    }
    // Create the staging inode with 0600 before any credential bytes are written.
    private static func writePrivateConfiguration(_ data: Data, to url: URL) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".mcp-" + UUID().uuidString)
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close(); try? FileManager.default.removeItem(at: temporary) }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard Darwin.rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
    private func string() -> Value { .object(["type": .string("string")]) }
    private func integer(_ min: Int, _ max: Int) -> Value { .object(["type": .string("integer"), "minimum": .int(min), "maximum": .int(max)]) }
    private func choice(_ values: [String]) -> Value { .object(["type": .string("string"), "enum": .array(values.map(Value.string))]) }
    private var stopped: Bool { !publish.hasActiveDestinations && !playback.isBusy && playback.readyState == .closed && !publish.isRecordingSignal }
    private func status() -> Value {
        .object(["mode": .string(selected == .publish ? "publish" : "playback"), "screenReady": .bool(selected == .publish ? !publish.captureIsStarting : selected == .playback),
                 "readyState": .string(String(describing: selected == .publish ? publish.readyState : playback.readyState)), "isBusy": .bool(selected == .publish ? publish.isBusy : playback.isBusy),
                 "source": .string(publish.source.rawValue), "isRecording": .bool(publish.isRecordingSignal), "physicalOutputVerified": .null,
                 "outputs": .array(selected == .publish ? publish.destinations.map { .object(["id": .string($0.id.uuidString), "readyState": .string(String(describing: $0.state))]) } : []),
                 "playbackEnhancement": .object(playback.preview.enhancementDiagnostics.mapValues(Value.string))])
    }
    private func result(_ value: Value) throws -> CallTool.Result {
        let data = try JSONEncoder().encode(value)
        return try .init(content: [.text(String(decoding: data, as: UTF8.self))], structuredContent: value)
    }
    private func validate(_ name: String, _ args: [String:Value]) throws {
        guard let (properties, required) = schemas[name], Set(args.keys).isSubset(of: Set(properties.keys)), required.allSatisfy({ args[$0] != nil }) else { throw MCPError.invalidParams("Missing or unknown arguments") }
        for (key,value) in args {
            guard let rule = properties[key]?.objectValue else { throw MCPError.invalidParams("Invalid argument") }
            switch rule["type"]?.stringValue {
            case "string":
                guard let text = value.stringValue, text.utf8.count <= 8192 else { throw MCPError.invalidParams("Invalid string") }
                if let values = rule["enum"]?.arrayValue, !values.contains(value) { throw MCPError.invalidParams("Invalid selection") }
            case "integer":
                guard let integer = value.intValue, integer >= (rule["minimum"]?.intValue ?? Int.min), integer <= (rule["maximum"]?.intValue ?? Int.max) else { throw MCPError.invalidParams("Invalid integer") }
            case "array":
                guard let values = value.arrayValue, values.count <= 16, values.allSatisfy({ ($0.stringValue?.utf8.count ?? 8193) <= 8192 }) else { throw MCPError.invalidParams("Invalid array") }
            default: throw MCPError.invalidParams("Invalid schema")
            }
        }
    }
    private func call(_ name: String, _ args: [String:Value]) async throws -> CallTool.Result {
        guard server != nil, let preference else { throw MCPError.invalidRequest("Sample not ready") }
        try validate(name, args)
        if name == "sample_stream_status" { return try result(status()) }
        guard !operating else { throw MCPError.invalidRequest("Another sample operation is in progress") }
        operating = true; defer { operating = false }
        switch name {
        case "hello_swift": return .init(content: [.text("Hello from HaishinKit on Swift!")])
        case "sample_open_stream":
            guard stopped, let mode = args["mode"]?.stringValue, ["publish","playback"].contains(mode) else { throw MCPError.invalidParams("Stop streams before switching") }
            if mode == "publish" {
                if selected == .publish { try await publish.setSource(.testSignal, preference: preference) }
                else { publish.prepareMcpTestSource() }
            }
            navigate?(mode == "publish" ? .publish : .playback)
        case "sample_configure_stream":
            guard stopped, let text = args["url"]?.stringValue, let url = URL(string: text), let scheme = url.scheme,
                  ["rtmp","rtmps","srt","http","https"].contains(scheme), url.host != nil else { throw MCPError.invalidParams("Invalid endpoint or stream active") }
            guard (args["bearerToken"]?.stringValue ?? "").isEmpty else { throw MCPError.invalidParams("HTTP bearer signaling is not yet supported by this Swift session") }
            var configured = url
            if ["rtmp","rtmps"].contains(scheme) {
                guard let value = PreferenceViewModel.makeURL(uri: text, streamName: args["streamName"]?.stringValue ?? "") else { throw MCPError.invalidParams("Invalid stream name") }
                configured = value
            }
            var config = HTTPSessionConfiguration()
            config.iceServers = args["iceServers"]?.arrayValue?.compactMap(\.stringValue) ?? []
            if selected == .publish { publish.mcpURL = configured; publish.mcpConfiguration = config }
            else {
                if ["http","https"].contains(scheme), let whep = args["whepURL"]?.stringValue, !whep.isEmpty {
                    guard let value = URL(string: whep), ["http","https"].contains(value.scheme), value.host != nil else { throw MCPError.invalidParams("Invalid WHEP URL") }; configured = value
                }
                playback.mcpURL = configured; playback.mcpConfiguration = config
            }
        case "sample_set_source":
            guard selected == .publish, stopped, let source = args["source"]?.stringValue.flatMap(PublishViewModel.Source.init(rawValue:)) else { throw MCPError.invalidParams("Stopped Publish screen required") }
            try await publish.setSource(source, preference: preference)
        case "sample_start_stream":
            guard selected == .publish ? publish.readyState == .closed : stopped else { throw MCPError.invalidRequest("Target stream is not stopped") }
            if selected == .publish { guard !publish.captureIsStarting else { throw MCPError.invalidRequest("Source starting") }; publish.startPublishing(preference, endpoint: publish.mcpURL, configuration: publish.mcpConfiguration) }
            else if selected == .playback { playback.start(preference, endpoint: playback.mcpURL, configuration: playback.mcpConfiguration) }
            else { throw MCPError.invalidRequest("Select a stream screen") }
        case "sample_stop_stream":
            if selected == .publish { publish.stopPublishing() } else { playback.stop() }
        case "sample_set_playback_enhancement":
            guard selected == .playback else { throw MCPError.invalidParams("Playback screen required") }
            playback.preview.superResolutionEnabled = args["mode"]?.stringValue == "super_resolution"
            return try result(status())
        case "sample_measure_playback":
            guard selected == .playback, let action = args["action"]?.stringValue else { throw MCPError.invalidParams("Playback screen required") }
            switch action {
            case "start","reset": playback.metricsEnabled = true; playback.mcpMetrics.start()
            case "stop": playback.metricsEnabled = false; playback.mcpMetrics.stop()
            case "snapshot": break
            default: throw MCPError.invalidParams("Invalid action")
            }
            return try result(playback.mcpMetrics.snapshot())
        case "capture_frame":
            guard selected == .publish || (selected == .playback && playback.readyState == .open) else { throw MCPError.invalidRequest("No approved visible media screen") }
            let frame = selected == .publish ? publish.mcpFrames : playback.mcpFrames
            return try await Task.detached { try frame.capture(maxWidth: args["maxWidth"]?.intValue ?? 1280, quality: args["quality"]?.intValue ?? 85) }.value
        case "sample_record_signal":
            guard selected == .publish, let action = args["action"]?.stringValue else { throw MCPError.invalidParams("Publish screen required") }
            switch action { case "start": try await publish.recordSignal(start: true); case "stop": try await publish.recordSignal(start: false); case "status": break; default: throw MCPError.invalidParams("Invalid action") }
            return try result(.object(["recording": .bool(publish.isRecordingSignal), "available": .bool(publish.signalRecording != nil)]))
        case "sample_read_signal_recording":
            guard let url = publish.signalRecording else { throw MCPError.invalidRequest("No finalized signal clip") }
            let offset = args["offset"]?.intValue ?? 0, maximum = args["length"]?.intValue ?? 65536
            guard offset >= 0, (1...65536).contains(maximum) else { throw MCPError.invalidParams("Invalid chunk bounds") }
            let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
            let size = try file.seekToEnd(); guard UInt64(offset) <= size else { throw MCPError.invalidParams("Offset exceeds clip") }
            try file.seek(toOffset: UInt64(offset)); let data = try file.read(upToCount: maximum) ?? Data()
            return try result(.object(["fileName": .string(url.lastPathComponent), "offset": .int(offset), "nextOffset": .int(offset+data.count), "totalBytes": .int(Int(size)), "complete": .bool(UInt64(offset+data.count) == size), "dataBase64": .string(data.base64EncodedString())]))
        default: throw MCPError.methodNotFound("Unknown sample tool")
        }
        return try result(status())
    }
}
