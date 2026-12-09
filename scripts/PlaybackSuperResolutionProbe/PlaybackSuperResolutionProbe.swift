// Run with the same transfer as the sample:
// ruby scripts/with_xcode.rb swift run PlaybackSuperResolutionProbe
// Synthetic buffer processing only; this does not measure playback or physical display latency.
import AVFoundation
import HaishinKit

@main struct Probe {
    private enum Failure: Error {
        case pixelBuffer(CVReturn)
        case sample(OSStatus)
    }

    static func main() async {
        if #available(macOS 26.0, iOS 26.0, tvOS 26.0, visionOS 26.0, *) { await run() }
        else { print("Requires OS version 26 or later") }
    }
    @available(macOS 26.0, iOS 26.0, tvOS 26.0, visionOS 26.0, *)
    static func run() async {
        for height in [360, 480] {
            let factors = SuperResolutionSampleBufferConverter.supportedScaleFactors(width: 640, height: height)
            print("640x\(height) supportedScaleFactors=\(factors)")
            let worker = SuperResolutionSampleBufferConverter()
            do {
                let start = Date()
                try await worker.prepare(width: 640, height: height)
                print("prepare ms", Date().timeIntervalSince(start) * 1000)
                var pixel: CVPixelBuffer?
                let allocationStatus = CVPixelBufferCreate(
                    nil, 640, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixel)
                guard allocationStatus == kCVReturnSuccess, let image = pixel else { throw Failure.pixelBuffer(allocationStatus) }
                CVPixelBufferLockBaseAddress(image, [])
                for plane in 0..<CVPixelBufferGetPlaneCount(image) {
                    memset(
                        CVPixelBufferGetBaseAddressOfPlane(image, plane), plane == 0 ? 100 : 128,
                        CVPixelBufferGetBytesPerRowOfPlane(image, plane) * CVPixelBufferGetHeightOfPlane(image, plane))
                }
                CVPixelBufferUnlockBaseAddress(image, [])
                var description: CMVideoFormatDescription?
                let descriptionStatus = CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &description)
                guard descriptionStatus == noErr, let description else { throw Failure.sample(descriptionStatus) }
                var samples = [Double]()
                for index in 0..<90 {
                    let pts = CMTime(value: Int64(index), timescale: 30)
                    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: pts, decodeTimeStamp: .invalid)
                    var sample: CMSampleBuffer?
                    let sampleStatus = CMSampleBufferCreateReadyWithImageBuffer(
                        allocator: nil, imageBuffer: image, formatDescription: description, sampleTiming: &timing, sampleBufferOut: &sample)
                    guard sampleStatus == noErr, let sample else { throw Failure.sample(sampleStatus) }
                    let before = Date()
                    let output = try await worker.convert(sample)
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
