import AVFoundation
import CoreImage
import Foundation
import HaishinKit
import ImageIO
import PAGHaishinKit
import UniformTypeIdentifiers

@main
struct PAGProbe {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 4 else { fatalError("PAGProbe FIRST.pag SECOND.pag OUTPUT_DIRECTORY") }
        let directory = URL(fileURLWithPath: args[3], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let mixer = MediaMixer(captureSessionMode: .manual)
        let output = ProgramOutput()
        await mixer.setVideoMixerSettings(.init(mode: .offscreen))
        try await Task { @ScreenActor in
            let screen = mixer.screen
            screen.size = CGSize(width: 640, height: 360)
            let background = ImageScreenObject()
            background.size = screen.size
            background.ciImage = CIFilter(
                name: "CICheckerboardGenerator",
                parameters: [
                    "inputWidth": 40, "inputColor0": CIColor(red: 0.13, green: 0.24, blue: 0.37),
                    "inputColor1": CIColor(red: 0.27, green: 0.41, blue: 0.56),
                ])?.outputImage?.cropped(to: CGRect(x: 0, y: 0, width: 640, height: 360))
            try screen.addChild(background)
        }.value
        await mixer.addOutput(output)
        await mixer.startRunning()
        var old: PAGScreenObject?
        for (index, path) in args[1...2].enumerated() {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let previous = old
            let next = try await Task { @ScreenActor in
                let next = try await PAGScreenObject(data: data, id: "pag-probe-\(index)")
                try mixer.screen.addChild(next)
                mixer.screen.removeChild(previous)
                await previous?.close()
                next.play()
                return next
            }.value
            old = next
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await Task.sleep(for: .seconds(12))
                    throw CocoaError(.fileReadUnknown)
                }
                group.addTask {
                    var count = 0
                    for await frame in output.frames {
                        count += 1
                        if count == 4 || count == 10 {
                            let url = directory.appendingPathComponent("file-\(index)-mixer-\(count).png")
                            guard let encoder = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
                            else { throw CocoaError(.fileWriteUnknown) }
                            CGImageDestinationAddImage(encoder, frame, nil)
                            guard CGImageDestinationFinalize(encoder) else { throw CocoaError(.fileWriteUnknown) }
                        }
                        if count == 10 { return }
                    }
                    throw CocoaError(.fileReadUnknown)
                }
                defer { group.cancelAll() }
                try await group.next()
            }
        }
        let last = old
        await Task { @ScreenActor in
            mixer.screen.removeChild(last)
            await last?.close()
        }.value
        await mixer.removeOutput(output)
        await mixer.stopRunning()
        print("Two files replaced in one MediaMixer session; four 640x360 output frames saved.")
    }
}
