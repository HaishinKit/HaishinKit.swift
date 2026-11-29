import CoreGraphics
import CoreImage
import CoreMedia
import CoreText
import Foundation

/// A moving, video-only 720p color-bar pattern. No capture device or audio source is required.
/// Add it to a screen; animation follows compositor timestamps and restarts after scene restoration.
public final class TestSignalScreenObject: ScreenObject {
    nonisolated public static let typeIdentifier = "testSignal"
    override public class var type: String { typeIdentifier }

    /// Pattern animation rate, from 1 through 240 frames per second. Defaults to 30.
    public var frameRate: Int = 30 {
        didSet {
            frameRate = max(1, min(240, frameRate))
            cachedFrame = nil
            invalidateLayout()
        }
    }

    override public var elements: [String: String] {
        get { additionalElements.merging(["frameRate": String(frameRate)]) { _, value in value } }
        set {
            additionalElements = newValue
            frameRate = Int(newValue["frameRate"] ?? "30") ?? 30
        }
    }

    override var shouldInvalidateLayout: Bool {
        get { isEffectivelyVisible }
        set { }
    }

    private var isEffectivelyVisible: Bool {
        var node: ScreenObject? = self
        while let current = node {
            if !current.isVisible { return false }
            node = current.parent
        }
        return true
    }

    private var additionalElements: [String: String] = [:]
    private var startTime: CMTime?
    private var bitmap: CGContext?
    private var cachedFrame: Int64?
    private var cachedImage: CGImage?
    private let patternSize = CGSize(width: 1280, height: 720)

    override public func makeBounds(_ size: CGSize) -> CGRect {
        super.makeBounds(size == .zero ? patternSize : size)
    }

    public func image(at time: CMTime) -> CGImage? {
        if bitmap == nil {
            bitmap = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard let bitmap else { return nil }
        var frame: Int64 = 0
        if time.isNumeric {
            if startTime == nil || time.epoch != startTime!.epoch || time < startTime! { startTime = time }
            let elapsed = CMTimeSubtract(time, startTime!)
            let limited = CMTimeMinimum(elapsed, CMTime(value: Int64(Int32.max), timescale: 1))
            let converted = CMTimeConvertScale(limited, timescale: Int32(frameRate), method: .roundTowardZero)
            if converted.isNumeric { frame = max(0, converted.value) }
        }
        if cachedFrame == frame { return cachedImage }
        TestSignalPattern.draw(in: bitmap, width: 1280, height: 720, frame: frame, frameRate: frameRate)
        cachedImage = bitmap.makeImage()
        cachedFrame = cachedImage == nil ? nil : frame
        return cachedImage
    }

    override public func makeImage(_ renderer: some ScreenRenderer) -> CIImage? {
        let visible = bounds.intersection(renderer.bounds)
        // Explicit empty content clears this generated source's previous renderer image.
        guard isEffectivelyVisible, !bounds.isEmpty, !visible.isEmpty else { return CIImage.empty() }
        guard let image = image(at: renderer.presentationTimeStamp) else { return CIImage.empty() }
        return CIImage(cgImage: image)
            .transformed(by: .init(scaleX: bounds.width / patternSize.width, y: bounds.height / patternSize.height))
            .cropped(to: CGRect(x: visible.minX - bounds.minX, y: bounds.maxY - visible.maxY,
                width: visible.width, height: visible.height))
    }
}

/// The bitmap drawing is also used by the existing timed test source.
public enum TestSignalPattern {
    public static func draw(in context: CGContext, width: Int, height: Int, frame: Int64, frameRate: Int = 30, subtitle: String = "") {
        guard width > 24, height > 160 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let colors: [(CGFloat, CGFloat, CGFloat)] = [(1,1,1), (1,1,0), (0,1,1), (0,1,0), (1,0,1), (1,0,0), (0,0,1), (0,0,0)]
        for (index, color) in colors.enumerated() {
            context.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
            context.fill(CGRect(x: index * width / 8, y: 0, width: (index + 1) * width / 8 - index * width / 8, height: height))
        }
        context.setFillColor(gray: 0, alpha: 0.85)
        context.fill(CGRect(x: 0, y: height - 140, width: width, height: 140))
        context.setFillColor(gray: 1, alpha: 1)
        let range = Int64(width - 24)
        let position = ((frame % range + range) % range * 9) % range
        context.fill(CGRect(x: Int(position), y: 10, width: 24, height: height - 160))
        let font = CTFontCreateWithName("Menlo" as CFString, 30, nil)
        let lines = ["HaishinKit  •  \(width) × \(height)  •  \(frameRate) fps  •  #\(frame)", subtitle]
        context.textMatrix = .identity
        for (index, value) in lines.enumerated() where !value.isEmpty {
            let text = NSAttributedString(string: value, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
            ])
            context.textPosition = CGPoint(x: 30, y: height - 55 - index * 45)
            CTLineDraw(CTLineCreateWithAttributedString(text as CFAttributedString), context)
        }
    }
}

