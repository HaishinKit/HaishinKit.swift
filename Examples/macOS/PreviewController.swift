import AppKit
import AVFoundation
import HaishinKit
import SwiftUI

/// A stable output keeps renderer changes independent of capture and connection lifetimes.
@MainActor
final class PreviewController: NSObject, ObservableObject, NSWindowDelegate, MediaMixerOutput, StreamOutput {
    enum Renderer: String, CaseIterable { case metal = "MTHKView", pip = "PiPView" }
    @Published var renderer: Renderer = .metal {
        didSet {
            guard renderer != oldValue else { return }
            updateFloatingRenderer()
        }
    }
    @Published var superResolutionEnabled = false {
        didSet { if oldValue != superResolutionEnabled { resetSuperResolution() } }
    }
    @Published private(set) var superResolutionStatus = "Normal scaling"
    private var superResolutionWorker: Any?
    private var superResolutionGeneration = UUID()
    private var superResolutionDimensions: CMVideoDimensions?
    private var superResolutionPreparing = false
    private var superResolutionProcessing = false
    private var superResolutionFailed = false
    private var superResolutionDropped = 0
    private var superResolutionFrames = 0
    private var superResolutionMilliseconds = 0.0
    private(set) var enhancementInputCount = 0
    private(set) var enhancementOutputCount = 0
    private(set) var enhancementPTSMatches = true
    private(set) var enhancementOutputWidth = 0
    private(set) var enhancementOutputHeight = 0
    var enhancementDiagnostics: [String: String] {
        ["status": superResolutionStatus, "enabled": String(superResolutionEnabled), "inputFrames": String(enhancementInputCount),
         "outputFrames": String(enhancementOutputCount), "processedFrames": String(superResolutionFrames),
         "skippedFrames": String(superResolutionDropped), "ptsPreserved": String(enhancementPTSMatches),
         "outputWidth": String(enhancementOutputWidth), "outputHeight": String(enhancementOutputHeight)]
    }
    @Published private(set) var isFloating = false
    var dynamicRangeMode: DynamicRangeMode = .sdr {
        didSet {
            (inlineView as? MTHKView)?.setDynamicRangeMode(dynamicRangeMode)
            (floatingView as? MTHKView)?.setDynamicRangeMode(dynamicRangeMode)
        }
    }
    var videoTrackId: UInt8? { UInt8.max }
    var audioTrackId: UInt8? { nil }
    private var inlineView: NSView?
    private var panel: NSPanel?
    private var floatingView: NSView?

    func install(_ view: NSView) {
        inlineView = view
        (view as? MTHKView)?.setDynamicRangeMode(dynamicRangeMode)
    }

    func toggleFloatingPreview() {
        if isFloating { closeFloatingPreview(); return }
        let panel = NSPanel(contentRect: .init(x: 0, y: 0, width: 480, height: 270),
                            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = String(localized: "Floating preview")
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.contentMinSize = .init(width: 240, height: 135)
        panel.delegate = self
        let view = makeView(renderer: renderer, frame: .init(x: 0, y: 0, width: 480, height: 270))
        panel.contentView = view
        floatingView = view
        self.panel = panel
        isFloating = true
        panel.center()
        panel.orderFrontRegardless()
    }

    fileprivate func makeView(renderer: Renderer, frame: CGRect) -> NSView {
        let view: NSView
        switch renderer {
        case .metal:
            let metal = MTHKView(frame: frame)
            metal.videoGravity = .resizeAspect
            metal.setDynamicRangeMode(dynamicRangeMode)
            view = metal
        case .pip:
            let pip = PiPHKView(frame: frame)
            pip.videoGravity = .resizeAspect
            view = pip
        }
        view.autoresizingMask = [.width, .height]
        return view
    }

    private func updateFloatingRenderer() {
        guard let panel else { return }
        let size = panel.contentView?.bounds.size ?? CGSize(width: 480, height: 270)
        let view = makeView(renderer: renderer, frame: CGRect(origin: .zero, size: size))
        panel.contentView = view
        floatingView = view
    }

    func closeFloatingPreview() {
        panel?.delegate = nil
        panel?.close()
        panel = nil
        floatingView = nil
        isFloating = false
    }

    func windowWillClose(_ notification: Notification) {
        panel = nil
        floatingView = nil
        isFloating = false
    }

    func selectTrack(_ id: UInt8?, mediaType: CMFormatDescription.MediaType) async {}
    nonisolated func mixer(_ mixer: MediaMixer, didOutput buffer: AVAudioPCMBuffer, when: AVAudioTime) {}
    nonisolated func stream(_ stream: some StreamConvertible, didOutput audio: AVAudioBuffer, when: AVAudioTime) {}
    nonisolated func mixer(_ mixer: MediaMixer, didOutput sampleBuffer: CMSampleBuffer) {
        Task { @MainActor in
            (self.inlineView as? any MediaMixerOutput)?.mixer(mixer, didOutput: sampleBuffer)
            (self.floatingView as? any MediaMixerOutput)?.mixer(mixer, didOutput: sampleBuffer)
        }
    }
    nonisolated func stream(_ stream: some StreamConvertible, didOutput video: CMSampleBuffer) {
        Task { @MainActor in
            self.displayPlayback(video) { video in
                (self.inlineView as? any StreamOutput)?.stream(stream, didOutput: video)
                (self.floatingView as? any StreamOutput)?.stream(stream, didOutput: video)
            }
        }
    }

    /// Invalidates in-flight output before stopping or switching streams. Worker teardown stays off the UI thread.
    func resetSuperResolution() {
        superResolutionGeneration = UUID()
        if #available(macOS 26.0, *), let worker = superResolutionWorker as? SuperResolutionSampleBufferConverter {
            Task { await worker.close() }
        }
        superResolutionWorker = nil
        superResolutionDimensions = nil
        superResolutionPreparing = false
        superResolutionProcessing = false
        superResolutionFailed = false
        superResolutionDropped = 0
        superResolutionFrames = 0
        superResolutionMilliseconds = 0
        enhancementInputCount = 0
        enhancementOutputCount = 0
        enhancementPTSMatches = true
        enhancementOutputWidth = 0
        enhancementOutputHeight = 0
        superResolutionStatus = superResolutionEnabled ? "Waiting for decoded video…" : "Normal scaling"
    }

    private func displayPlayback(_ video: CMSampleBuffer, display: @escaping @MainActor (CMSampleBuffer) -> Void) {
        enhancementInputCount += 1
        let render = display
        let display: @MainActor (CMSampleBuffer) -> Void = { output in
            self.enhancementOutputCount += 1
            if let image = output.imageBuffer {
                self.enhancementOutputWidth = CVPixelBufferGetWidth(image)
                self.enhancementOutputHeight = CVPixelBufferGetHeight(image)
            }
            self.enhancementPTSMatches = self.enhancementPTSMatches && output.presentationTimeStamp == video.presentationTimeStamp
            render(output)
        }
        guard superResolutionEnabled else { display(video); return }
        guard #available(macOS 26.0, *) else {
            superResolutionStatus = "Requires macOS 26 · Normal scaling"
            display(video)
            return
        }
        guard let image = video.imageBuffer else { display(video); return }
        let dimensions = CMVideoDimensions(width: Int32(CVPixelBufferGetWidth(image)), height: Int32(CVPixelBufferGetHeight(image)))
        if superResolutionDimensions?.width != dimensions.width || superResolutionDimensions?.height != dimensions.height {
            resetSuperResolution()
            superResolutionDimensions = dimensions
            enhancementInputCount = 1
        }
        guard !superResolutionFailed else { display(video); return }
        let generation = superResolutionGeneration
        guard let worker = superResolutionWorker as? SuperResolutionSampleBufferConverter else {
            if !superResolutionPreparing {
                superResolutionPreparing = true
                superResolutionStatus = "Preparing 2× super resolution… · Normal scaling"
                let worker = SuperResolutionSampleBufferConverter()
                Task {
                    do {
                        try await worker.prepare(width: Int(dimensions.width), height: Int(dimensions.height))
                        guard generation == superResolutionGeneration else { await worker.close(); return }
                        superResolutionWorker = worker
                        superResolutionPreparing = false
                        superResolutionStatus = "\(dimensions.width)×\(dimensions.height) → \(dimensions.width * 2)×\(dimensions.height * 2) · 2×"
                    } catch {
                        await worker.close()
                        guard generation == superResolutionGeneration else { return }
                        superResolutionPreparing = false
                        superResolutionFailed = true
                        let factors = SuperResolutionSampleBufferConverter.supportedScaleFactors(width: Int(dimensions.width), height: Int(dimensions.height))
                        superResolutionStatus = "2× unavailable (factors: \(factors)) · Normal scaling · \(error)"
                    }
                }
            }
            display(video)
            return
        }
        // At most one frame is retained for processing. Never build latency by queueing frames.
        guard !superResolutionProcessing else { superResolutionDropped += 1; return }
        superResolutionProcessing = true
        Task {
            let start = ContinuousClock.now
            do {
                let output = try await worker.convert(video)
                guard generation == superResolutionGeneration else { return }
                superResolutionProcessing = false
                superResolutionFrames += 1
                let elapsed = start.duration(to: .now).components
                superResolutionMilliseconds += Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
                display(output)
                if superResolutionFrames == 1 || superResolutionFrames % 30 == 0 {
                    superResolutionStatus = String(format: "%d×%d → %d×%d · 2× · %.1f ms avg · %d skipped", dimensions.width, dimensions.height,
                                                  dimensions.width * 2, dimensions.height * 2, superResolutionMilliseconds / Double(superResolutionFrames), superResolutionDropped)
                }
            } catch {
                guard generation == superResolutionGeneration else { return }
                superResolutionProcessing = false
                superResolutionFailed = true
                superResolutionStatus = "Super resolution failed · Normal scaling · \(error)"
                display(video)
                await worker.close()
            }
        }
    }

}

struct StudioPreviewSurface: NSViewRepresentable {
    let controller: PreviewController
    let renderer: PreviewController.Renderer
    func makeNSView(context: Context) -> NSView {
        let view = controller.makeView(renderer: renderer, frame: .zero)
        controller.install(view)
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct PreviewControls: View {
    @ObservedObject var controller: PreviewController
    var body: some View {
        HStack {
            Picker(String(localized: "Preview renderer"), selection: $controller.renderer) {
                ForEach(PreviewController.Renderer.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().fixedSize().accessibilityLabel(String(localized: "Preview renderer"))
            Button {
                controller.toggleFloatingPreview()
            } label: {
                Label(controller.isFloating ? String(localized: "Close floating preview") : String(localized: "Open floating preview"),
                      systemImage: controller.isFloating ? "pip.exit" : "pip.enter")
            }
            .help(String(localized: "Show video in an always-on-top window."))
        }
    }
}

struct PreviewWindowButton: View {
    @ObservedObject var controller: PreviewController
    private var actionTitle: String { controller.isFloating ? String(localized:"Close floating video preview") : String(localized:"Open floating video preview") }
    var body: some View {
        Button { controller.toggleFloatingPreview() } label: {
            Label(actionTitle,systemImage:"square.on.square").labelStyle(.iconOnly)
                .frame(minWidth:32,minHeight:32)
        }.buttonStyle(.borderless).help(actionTitle).accessibilityLabel(actionTitle)
    }
}
