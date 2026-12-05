// Compile with swiftc -O -parse-as-library and link to a release build of HaishinKit on macOS.
// Add -D BENCHMARK_ENCODERS and link AOMHaishinKit and VPXHaishinKit to include encoder measurements.
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import HaishinKit
#if BENCHMARK_ENCODERS
import AOMHaishinKit
import VPXHaishinKit
import os
#endif

private enum BenchmarkError: Error {
    case coreMedia(OSStatus)
    case unexpectedOutput
}

private func check(_ status: OSStatus) throws {
    guard status == noErr else { throw BenchmarkError.coreMedia(status) }
}

private func makeFrame(format: OSType, width: Int, height: Int, index: Int) throws -> CMSampleBuffer {
    var image: CVPixelBuffer?
    try check(CVPixelBufferCreate(nil, width, height, format, nil, &image))
    guard let image else { throw BenchmarkError.unexpectedOutput }
    try check(CVPixelBufferLockBaseAddress(image, []))
    if format == kCVPixelFormatType_32BGRA {
        let rowBytes = CVPixelBufferGetBytesPerRow(image)
        let data = CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to: UInt8.self)
        let colors: [(UInt8, UInt8, UInt8)] = [(0, 0, 0), (255, 255, 255), (0, 0, 255), (255, 0, 0)]
        for y in 0..<height {
            for x in 0..<width {
                let (b, g, r) = colors[(x / (width / 4) + index) % colors.count]
                let pixel = data + y * rowBytes + x * 4
                pixel[0] = b
                pixel[1] = g
                pixel[2] = r
                pixel[3] = 255
            }
        }
    } else {
        let full = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let luma: [UInt8] = full ? [0, 255, 76, 29] : [16, 235, 81, 41]
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        let uvStride = CVPixelBufferGetBytesPerRowOfPlane(image, 1)
        let yData = CVPixelBufferGetBaseAddressOfPlane(image, 0)!.assumingMemoryBound(to: UInt8.self)
        let uvData = CVPixelBufferGetBaseAddressOfPlane(image, 1)!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                yData[y * yStride + x] = luma[(x / (width / 4) + index) % luma.count]
            }
        }
        let cb: [UInt8] = full ? [128, 128, 85, 255] : [128, 128, 90, 240]
        let cr: [UInt8] = full ? [128, 128, 255, 107] : [128, 128, 240, 110]
        for y in 0..<(height / 2) {
            for x in 0..<(width / 2) {
                let bar = (x / (width / 8) + index) % cb.count
                uvData[y * uvStride + x * 2] = cb[bar]
                uvData[y * uvStride + x * 2 + 1] = cr[bar]
            }
        }
    }
    try check(CVPixelBufferUnlockBaseAddress(image, []))
    CVBufferSetAttachment(image, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    var description: CMVideoFormatDescription?
    try check(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &description))
    guard let description else { throw BenchmarkError.unexpectedOutput }
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60),
                                    presentationTimeStamp: CMTime(value: Int64(index), timescale: 60),
                                    decodeTimeStamp: .invalid)
    var frame: CMSampleBuffer?
    try check(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: description,
                                                      sampleTiming: &timing, sampleBufferOut: &frame))
    guard let frame else { throw BenchmarkError.unexpectedOutput }
    return frame
}

private func barCenters(_ frame: CMSampleBuffer, input: CMSampleBuffer, size: CGSize) throws -> [[UInt8]] {
    guard let image = frame.imageBuffer,
          frame.presentationTimeStamp == input.presentationTimeStamp, frame.duration == input.duration,
          CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_420YpCbCr8Planar,
          CVPixelBufferGetWidth(image) == Int(size.width), CVPixelBufferGetHeight(image) == Int(size.height) else {
        throw BenchmarkError.unexpectedOutput
    }
    try check(CVPixelBufferLockBaseAddress(image, .readOnly))
    defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    return (0..<3).map { plane in
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(image, plane)
        let width = CVPixelBufferGetWidthOfPlane(image, plane)
        let height = CVPixelBufferGetHeightOfPlane(image, plane)
        let data = CVPixelBufferGetBaseAddressOfPlane(image, plane)!.assumingMemoryBound(to: UInt8.self)
        return (0..<4).map { bar in data[(height / 2) * rowBytes + (bar * 2 + 1) * width / 8] }
    }
}

private struct Measurement {
    var times: [UInt64] = []
    var cpu: UInt64 = 0
    var pixels: [[UInt8]] = []

    func printSummary(_ name: String) {
        let ordered = times.sorted()
        let median = Double(ordered[ordered.count / 2]) / 1e6
        let p95 = Double(ordered[(ordered.count * 95 + 99) / 100 - 1]) / 1e6
        let cpuPerFrame = Double(cpu) / Double(ordered.count) / 1e6
        let summary = String(format: "%@ median=%.3f ms p95=%.3f ms CPU/frame=%.3f ms",
                             name, median, p95, cpuPerFrame)
        print(pixels.isEmpty ? summary : "\(summary) centers=\(pixels)")
    }
}

@main
struct VideoCodecPixelTransferBenchmark {
    static func main() throws {
        #if BENCHMARK_ENCODERS
        if CommandLine.arguments.dropFirst().first == "--software-fanout" {
            try benchmarkSoftwareFanout()
            return
        }
        #endif
        let strategies: [VideoCodecInputConverter.Strategy] = [.videoToolbox, .vImage]
        let formats = [("BGRA", kCVPixelFormatType_32BGRA),
                       ("NV12 video", kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                       ("NV12 full", kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)]
        for (name, format) in formats {
            let frames = try (0..<8).map { try makeFrame(format: format, width: 1920, height: 1080, index: $0) }
            for size in [CGSize(width: 1920, height: 1080), CGSize(width: 1280, height: 720)] {
                print("\(name) 1920x1080 -> \(Int(size.width))x\(Int(size.height))")
                let converters = try strategies.map { try VideoCodecInputConverter(videoSize: size, strategy: $0) }
                var results = [Measurement(), Measurement()]
                for (index, converter) in converters.enumerated() {
                    for _ in 0..<4 {
                        for frame in frames { _ = try autoreleasepool { try converter.convert(frame) } }
                    }
                    results[index].pixels = try barCenters(converter.convert(frames[0]), input: frames[0], size: size)
                }
                let videoRangeBlackWhite: [UInt8] = [16, 235]
                for result in results {
                    guard zip(result.pixels[0].prefix(2), videoRangeBlackWhite).allSatisfy({
                        abs(Int($0.0) - Int($0.1)) <= 1
                    }), result.pixels[1].prefix(2) == [128, 128], result.pixels[2].prefix(2) == [128, 128] else {
                        throw BenchmarkError.unexpectedOutput
                    }
                }
                for round in 0..<6 {
                    for index in [round % 2, 1 - round % 2] {
                        let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
                        for frameIndex in 0..<80 {
                            try autoreleasepool {
                                let start = DispatchTime.now().uptimeNanoseconds
                                let output = try converters[index].convert(frames[frameIndex % frames.count])
                                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                                withExtendedLifetime(output) { results[index].times.append(elapsed) }
                            }
                        }
                        results[index].cpu += clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu
                    }
                }
                for (index, strategy) in strategies.enumerated() { results[index].printSummary(String(describing: strategy)) }
            }
        }
        #if BENCHMARK_ENCODERS
        try benchmarkEncoders(strategies)
        #endif
    }

    #if BENCHMARK_ENCODERS
    // Headless substitute for Metal preview and AVAssetWriter. Requires ffmpeg and ffprobe on PATH.
    private static func benchmarkSoftwareFanout() throws {
        let width = 1920
        let height = 1080
        let frames = try (0..<8).map {
            try makeFrame(format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, width: width, height: height, index: $0)
        }
        let frameCount = 150
        let sequence = try (0..<frameCount).map { index in
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                            presentationTimeStamp: CMTime(value: Int64(index), timescale: 30),
                                            decodeTimeStamp: .invalid)
            var timed: CMSampleBuffer?
            try check(CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: frames[index % frames.count],
                                                           sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                                           sampleBufferOut: &timed))
            guard let timed else { throw BenchmarkError.unexpectedOutput }
            return timed
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let scenarios: [(String, Bool, VideoCodecInputConverter.Strategy)] = [
            ("NV12 / VT", false, .videoToolbox), ("I420 / VT", true, .videoToolbox), ("NV12 / vImage", false, .vImage)
        ]
        for round in 0..<3 {
            for offset in scenarios.indices {
                let (label, sharedI420, strategy) = scenarios[(offset + round) % scenarios.count]
                let recording = directory.appendingPathComponent("recording.mp4")
                let preview = directory.appendingPathComponent("preview.crc")
                let ffmpeg = Process()
                let pipe = Pipe()
                ffmpeg.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                ffmpeg.arguments = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-filter_threads", "2",
                    "-f", "rawvideo", "-pixel_format", sharedI420 ? "yuv420p" : "nv12", "-video_size", "\(width)x\(height)",
                    "-framerate", "30", "-i", "pipe:0",
                    "-map", "0:v", "-c:v", "libx264", "-preset", "ultrafast", "-threads", "2", recording.path,
                    "-map", "0:v", "-vf", "scale=640:360,format=bgra", "-threads", "1", "-f", "framecrc", preview.path]
                ffmpeg.standardInput = pipe

                let sharedConverter = sharedI420 ? try VideoCodecInputConverter(
                    videoSize: CGSize(width: width, height: height), strategy: .videoToolbox
                ) : nil
                let encoder = try VPXVideoCodecFactory(pixelTransferStrategy: strategy).make(
                    .vp9, operation: .encode, configuration: VideoCodecConfiguration(
                        videoSize: CGSize(width: 1280, height: 720), bitRate: 2_000_000))
                defer { encoder.invalidate() }
                let count = OSAllocatedUnfairLock(initialState: 0)
                let output: VideoCodecOutputHandler = { _ in count.withLock { $0 += 1 } }
                var vpx = Measurement()
                let start = DispatchTime.now().uptimeNanoseconds
                try ffmpeg.run()
                defer {
                    try? pipe.fileHandleForWriting.close()
                    if ffmpeg.isRunning { ffmpeg.terminate() }
                }
                for sample in sequence {
                    try autoreleasepool {
                        let frame = try sharedConverter?.convert(sample) ?? sample
                        try pipe.fileHandleForWriting.write(contentsOf: rawPlanes(frame, sharedI420: sharedI420))
                        let encodeStart = DispatchTime.now().uptimeNanoseconds
                        try encoder.convert(frame, output: output)
                        vpx.times.append(DispatchTime.now().uptimeNanoseconds - encodeStart)
                    }
                }
                try encoder.finish(output: output)
                try pipe.fileHandleForWriting.close()
                ffmpeg.waitUntilExit()
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
                guard ffmpeg.terminationStatus == 0, count.withLock({ $0 }) == frameCount else {
                    throw BenchmarkError.unexpectedOutput
                }
                let previewCount = try String(contentsOf: preview, encoding: .utf8).split(separator: "\n").filter {
                    !$0.hasPrefix("#")
                }.count
                let probe = Process()
                probe.executableURL = ffmpeg.executableURL
                probe.arguments = ["ffprobe", "-v", "error", "-select_streams", "v:0", "-count_frames",
                                   "-show_entries", "stream=nb_read_frames", "-of", "csv=p=0", recording.path]
                let probeOutput = Pipe()
                probe.standardOutput = probeOutput
                try probe.run()
                let decoded = Int(String(decoding: probeOutput.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines))
                probe.waitUntilExit()
                guard probe.terminationStatus == 0, decoded == frameCount, previewCount == frameCount else {
                    throw BenchmarkError.unexpectedOutput
                }
                let p95 = Double(vpx.times.sorted()[(frameCount * 95 + 99) / 100 - 1]) / 1e6
                print(String(format: "%@ run=%d elapsed=%.3f s fps=%.1f VP9 p95=%.3f ms frames preview/record/VP9=%d/%d/%d",
                             label, round + 1, elapsed, Double(frameCount) / elapsed, p95, previewCount, decoded ?? 0, frameCount))
            }
        }
    }

    private static func rawPlanes(_ frame: CMSampleBuffer, sharedI420: Bool) throws -> Data {
        guard let image = frame.imageBuffer else { throw BenchmarkError.unexpectedOutput }
        try check(CVPixelBufferLockBaseAddress(image, .readOnly))
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        var data = Data()
        data.reserveCapacity(CVPixelBufferGetWidth(image) * CVPixelBufferGetHeight(image) * 3 / 2)
        for plane in 0..<CVPixelBufferGetPlaneCount(image) {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(image, plane) else { throw BenchmarkError.unexpectedOutput }
            let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(image, plane)
            let width = CVPixelBufferGetWidthOfPlane(image, plane) * (plane == 1 && !sharedI420 ? 2 : 1)
            let height = CVPixelBufferGetHeightOfPlane(image, plane)
            for row in 0..<height {
                data.append((base + row * rowBytes).assumingMemoryBound(to: UInt8.self), count: width)
            }
        }
        return data
    }

    private static func benchmarkEncoders(_ strategies: [VideoCodecInputConverter.Strategy]) throws {
        let frames = try (0..<8).map {
            try makeFrame(format: kCVPixelFormatType_32BGRA, width: 1280, height: 720, index: $0)
        }
        let sequence = try (0..<150).map { index in
            var timed: CMSampleBuffer?
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                            presentationTimeStamp: CMTime(value: Int64(index), timescale: 30),
                                            decodeTimeStamp: .invalid)
            try check(CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: frames[index % frames.count],
                                                           sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                                           sampleBufferOut: &timed))
            guard let timed else { throw BenchmarkError.unexpectedOutput }
            return timed
        }
        let configuration = VideoCodecConfiguration(videoSize: CGSize(width: 1280, height: 720), bitRate: 2_000_000)
        let codecs: [(String, VideoCodecType)] = [("AV1", .av1), ("VP8", .vp8), ("VP9", .vp9)]
        for (name, codec) in codecs {
            var results = [Measurement(), Measurement()]
            for round in 0..<4 {
                for index in [round % 2, 1 - round % 2] {
                    let strategy = strategies[index]
                    let factory: any VideoCodecFactory = codec == .av1
                        ? AOMVideoCodecFactory(pixelTransferStrategy: strategy)
                        : VPXVideoCodecFactory(pixelTransferStrategy: strategy)
                    let encoder = try factory.make(codec, operation: .encode, configuration: configuration)
                    defer { encoder.invalidate() }
                    let count = OSAllocatedUnfairLock(initialState: 0)
                    let output: VideoCodecOutputHandler = { _ in count.withLock { $0 += 1 } }
                    let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
                    for frame in sequence {
                        try autoreleasepool {
                            let start = DispatchTime.now().uptimeNanoseconds
                            try encoder.convert(frame, output: output)
                            results[index].times.append(DispatchTime.now().uptimeNanoseconds - start)
                        }
                    }
                    try encoder.finish(output: output)
                    results[index].cpu += clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu
                    guard count.withLock({ $0 }) == sequence.count else { throw BenchmarkError.unexpectedOutput }
                }
            }
            print("\(name) BGRA 1280x720, 600 output frames per strategy")
            for (index, strategy) in strategies.enumerated() { results[index].printSummary(String(describing: strategy)) }
        }
    }
    #endif
}
