// Compile with the same display worker as the sample:
// /usr/bin/ruby scripts/with_xcode.rb xcrun swiftc -parse-as-library \
//   Examples/macOS/PlaybackSuperResolution.swift scripts/PlaybackSuperResolutionProbe.swift -o /tmp/hk-sr-probe
// Synthetic buffer processing only; this does not measure playback or physical display latency.
import AVFoundation
import VideoToolbox

@main struct Probe {
    static func main() async {
        if #available(macOS 26.0, *) { await run() } else { print("Requires macOS 26 or later") }
    }
    @available(macOS 26.0, *)
    static func run() async {
        print("isSupported=\(VTLowLatencySuperResolutionScalerConfiguration.isSupported)")
        for height in [360, 480] {
            print(
                "640x\(height) supportedScaleFactors=\(VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(frameWidth: 640, frameHeight: height))"
            )
            let worker = PlaybackSuperResolution()
            do {
                let start = Date()
                print(try await worker.prepare(width: 640, height: height), "prepare ms", Date().timeIntervalSince(start) * 1000)
                var pixel: CVPixelBuffer?
                CVPixelBufferCreate(
                    nil, 640, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixel)
                let image = pixel!
                CVPixelBufferLockBaseAddress(image, [])
                for plane in 0..<CVPixelBufferGetPlaneCount(image) {
                    memset(
                        CVPixelBufferGetBaseAddressOfPlane(image, plane), plane == 0 ? 100 : 128,
                        CVPixelBufferGetBytesPerRowOfPlane(image, plane) * CVPixelBufferGetHeightOfPlane(image, plane))
                }
                CVPixelBufferUnlockBaseAddress(image, [])
                var description: CMVideoFormatDescription?
                CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &description)
                var samples = [Double]()
                for index in 0..<90 {
                    let pts = CMTime(value: Int64(index), timescale: 30)
                    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: pts, decodeTimeStamp: .invalid)
                    var sample: CMSampleBuffer?
                    CMSampleBufferCreateReadyWithImageBuffer(
                        allocator: nil, imageBuffer: image, formatDescription: description!, sampleTiming: &timing, sampleBufferOut: &sample)
                    let before = Date()
                    let output = try await worker.process(sample!)
                    samples.append(Date().timeIntervalSince(before) * 1000)
                    precondition(output.presentationTimeStamp == pts)
                    precondition(CVPixelBufferGetWidth(output.imageBuffer!) == 1280)
                    precondition(CVPixelBufferGetHeight(output.imageBuffer!) == height * 2)
                    precondition(output.duration == timing.duration)
                    if index == 0 { print("output=\(CVPixelBufferGetWidth(output.imageBuffer!))x\(CVPixelBufferGetHeight(output.imageBuffer!)) PTS preserved") }
                }
                print("90 synthetic frames mean ms", samples.reduce(0, +) / Double(samples.count), "max ms", samples.max()!)
            } catch { print("FAILED", error) }
            await worker.close()
        }
    }
}
