import CoreGraphics
import Foundation
import ImageIO

// Compile with the three Scene model source files, through scripts/with_xcode.rb.
// Creates original geometric artwork; no external image or font is required.
@main
struct CustomTimerSceneFixture {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else {
            fatalError("Usage: custom-timer-fixture OUTPUT_DIRECTORY LICENSE_FILE")
        }
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let clockURL = output.appendingPathComponent("clock.png")
        let context = CGContext(data: nil, width: 96, height: 96, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
        context.setStrokeColor(CGColor(red: 0.1, green: 0.25, blue: 0.3, alpha: 1))
        context.setLineWidth(4)
        context.strokeEllipse(in: CGRect(x: 8, y: 8, width: 80, height: 80))
        for tick in 0..<12 {
            let angle = Double(tick) * .pi / 6
            context.setLineWidth(tick % 3 == 0 ? 3 : 1.5)
            context.move(to: CGPoint(x: 48 + cos(angle) * 32, y: 48 + sin(angle) * 32))
            context.addLine(to: CGPoint(x: 48 + cos(angle) * 36, y: 48 + sin(angle) * 36))
            context.strokePath()
        }
        context.setLineCap(.round)
        context.setLineWidth(5)
        context.move(to: CGPoint(x: 29, y: 59))
        context.addLine(to: CGPoint(x: 48, y: 48))
        context.addLine(to: CGPoint(x: 73, y: 63))
        context.strokePath()
        context.setFillColor(CGColor(red: 0.15, green: 0.5, blue: 0.7, alpha: 1))
        context.fillEllipse(in: CGRect(x: 44, y: 44, width: 8, height: 8))
        let destination = CGImageDestinationCreateWithURL(clockURL as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        guard CGImageDestinationFinalize(destination) else { fatalError("PNG encoding failed") }
        let png = try Data(contentsOf: clockURL)
        let licenseText = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)
        let license = SceneAssetLicense(spdxId: "BSD-3-Clause",
            url: "https://github.com/HaishinKit/HaishinKit.swift/blob/2.3.3/LICENSE.md", terms: licenseText)
        // These keys are an example application's private vocabulary, not standard timer fields.
        func timer(_ id: String, mode: String, left: Int) -> ScreenObjectSnapshot {
            .init(type: "example.timer", id: id, size: .init(width: 320, height: 180),
                layoutMargin: .init(top: 24, left: left), elements: [
                    "mode": mode, "durationMilliseconds": "300000", "elapsedMilliseconds": "12000",
                    "isRunning": "false", "clockImage": "media/clock.png", "clockAssetId": "clock-face"
                ])
        }
        let scene = ScreenObjectSnapshot(type: "container", id: "custom-timers", size: .init(width: 720, height: 240),
            children: [timer("countdown", mode: "countdown", left: 24), timer("timer", mode: "countup", left: 376)])
        let rights = SceneRights(assets: [.init(id: "clock-face", mediaPath: "media/clock.png",
            title: "Original clock illustration", creators: ["HaishinKit contributors"], license: license,
            credit: "Clock illustration generated for this scene example.", permissions: ["templateRedistribution": "unknown"])],
            scene: .init(title: "Custom timers / タイマー例", creators: ["HaishinKit contributors"], license: license,
                credit: "Hypothetical TimerScreenObject persistence example; no built-in timer renderer is provided."))
        let file = try SceneFile(snapshot: scene, resources: ["clock.png": png], rights: rights)
        try file.encoded(includeCredits: true).write(to: output.appendingPathComponent("custom-timers.scene"))
        print("Created custom-timers.scene with two custom nodes and clock.png (\(png.count) bytes)")
    }
}
