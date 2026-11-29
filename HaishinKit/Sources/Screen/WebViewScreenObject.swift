#if canImport(WebKit) && !os(tvOS)
import CoreImage
import Foundation
import WebKit

/// Renders a web page as a video-only overlay. Web audio is not captured by MediaMixer.
///
/// Snapshots run on the main actor, with at most one request in flight. Call `stop()`
/// before discarding an object to stop page scripts and release its browser resources.
/// Only load trusted scene files: HTML may execute scripts and make network requests.
public final class WebViewScreenObject: ScreenObject {
    nonisolated public static let typeIdentifier = "webView"
    override public class var type: String { typeIdentifier }

    /// An HTTP(S) page URL, also used as the base URL for inline HTML.
    public var url: URL? { didSet { resetPage() } }
    /// Inline HTML. When nonempty, takes precedence over `url`.
    public var html = "" { didSet { resetPage() } }
    /// Maximum snapshot requests per second, clamped to 1...30. Defaults to 15.
    public var frameRate = 15 { didSet { frameRate = min(30, max(1, frameRate)) } }
    /// Whether page rendering is enabled. This transient state is not saved in scene files.
    public private(set) var isRunning = true

    override public var elements: [String: String] {
        get { extra.merging(["url": url?.absoluteString ?? "", "html": html, "frameRate": String(frameRate)]) { _, new in new } }
        set {
            extra = newValue
            url = URL(string: newValue["url"] ?? "")
            html = newValue["html"] ?? ""
            frameRate = Int(newValue["frameRate"] ?? "15") ?? 15
        }
    }

    override var shouldInvalidateLayout: Bool {
        get { isRunning && effectivelyVisible }
        set { }
    }

    private var effectivelyVisible: Bool {
        var node: ScreenObject? = self
        while let current = node {
            if !current.isVisible { return false }
            node = current.parent
        }
        return true
    }
    private var extra: [String: String] = [:]
    private var browser: WebPageRenderer?
    private var image: CIImage?
    private var revision = 0
    private var pending: Task<Void, Never>?
    private var lastRequest: TimeInterval?
    private var imageSize: CGSize = .zero

    /// Resumes snapshot rendering. A stopped browser is recreated on the next visible frame.
    public func start() { isRunning = true; invalidateLayout() }

    /// Stops the page, clears its image, and releases the browser on the main actor.
    public func stop() {
        isRunning = false
        resetPage()
    }

    override public func makeBounds(_ size: CGSize) -> CGRect {
        super.makeBounds(size == .zero ? CGSize(width: 1280, height: 720) : size)
    }

    override func draw(_ renderer: some ScreenRenderer) {
        guard isRunning else { return }
        super.draw(renderer)
    }

    override public func makeImage(_ renderer: some ScreenRenderer) -> CIImage? {
        let visible = bounds.intersection(renderer.bounds)
        guard isRunning, effectivelyVisible, !visible.isEmpty,
              !html.isEmpty || ["http", "https"].contains(url?.scheme?.lowercased() ?? ""),
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0,
              bounds.width <= 4096, bounds.height <= 4096,
              bounds.width * bounds.height <= 8_388_608 else { return CIImage.empty() }
        if imageSize != bounds.size { image = nil }
        requestImage(size: bounds.size)
        guard let image else { return CIImage.empty() }
        return image.transformed(by: .init(scaleX: bounds.width / image.extent.width, y: bounds.height / image.extent.height))
            .cropped(to: CGRect(x: visible.minX - bounds.minX, y: bounds.maxY - visible.maxY, width: visible.width, height: visible.height))
    }

    private func resetPage() {
        revision += 1
        image = nil
        lastRequest = nil
        let old = browser
        browser = nil
        Task { @MainActor in old?.close() }
        invalidateLayout()
    }

    private func requestImage(size: CGSize) {
        guard pending == nil else { return }
        let now = Date.timeIntervalSinceReferenceDate
        if let lastRequest, now >= lastRequest, now - lastRequest < 1.0 / Double(frameRate) { return }
        self.lastRequest = now
        let version = revision
        let url = url
        let html = html
        let existing = browser
        pending = Task { @ScreenActor [weak self] in
            let page: WebPageRenderer
            if let existing { page = existing } else { page = await WebPageRenderer(url: url, html: html) }
            let snapshot = await page.snapshot(size: size)
            guard let self else { await page.close(); return }
            self.pending = nil
            guard self.revision == version, self.isRunning else { await page.close(); return }
            self.browser = page
            self.image = snapshot.map { CIImage(cgImage: $0) }
            self.imageSize = size
            self.invalidateLayout()
        }
    }

    // Uses the production asynchronous path in rendering tests.
    func waitForPendingImage() async { await pending?.value }
}

@MainActor
private final class WebPageRenderer: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?

    deinit {
        let view = webView
        Task { @MainActor in
            view?.stopLoading()
            view?.navigationDelegate = nil
        }
    }

    init(url: URL?, html: String) {
        super.init()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.underPageBackgroundColor = .clear
        #if !os(macOS)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        #endif
        webView = view
        view.navigationDelegate = self
        if !html.isEmpty {
            view.loadHTMLString(html, baseURL: Self.allowed(url) ? url : nil)
        } else if let url, Self.allowed(url) {
            view.load(URLRequest(url: url))
        }
    }

    func snapshot(size: CGSize) async -> CGImage? {
        guard let webView else { return nil }
        webView.frame = CGRect(origin: .zero, size: size)
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        configuration.snapshotWidth = NSNumber(value: Double(size.width))
        return await withCheckedContinuation { continuation in
            webView.takeSnapshot(with: configuration) { image, _ in
                guard let image else { continuation.resume(returning: nil); return }
                #if os(macOS)
                var rect = CGRect(origin: .zero, size: size)
                continuation.resume(returning: image.cgImage(forProposedRect: &rect, context: nil, hints: nil))
                #else
                continuation.resume(returning: image.cgImage)
                #endif
            }
        }
    }

    func close() {
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        let url = navigationAction.request.url
        return Self.allowed(url) || url?.absoluteString == "about:blank" ? .allow : .cancel
    }

    private static func allowed(_ url: URL?) -> Bool {
        ["http", "https"].contains(url?.scheme?.lowercased() ?? "")
    }
}
#endif
