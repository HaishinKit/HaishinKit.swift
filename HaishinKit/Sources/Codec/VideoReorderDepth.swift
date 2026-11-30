import CoreMedia
import Foundation

/// The bitstream's decoded-picture reorder bound, not a wall-clock timeout.
enum VideoReorderDepth {
    static func value(for format: CMFormatDescription) -> Int {
        guard format.mediaSubType == .h264 || format.mediaSubType == .hevc else { return 0 }
        let avc = format.mediaSubType == .h264
        var count = 0
        func parameter(_ index: Int) -> Data? {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            var header = Int32(0)
            let status = avc ? CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index,
                parameterSetPointerOut: &pointer, parameterSetSizeOut: &size, parameterSetCountOut: &count,
                nalUnitHeaderLengthOut: &header) : CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: index,
                parameterSetPointerOut: &pointer, parameterSetSizeOut: &size, parameterSetCountOut: &count,
                nalUnitHeaderLengthOut: &header)
            guard status == noErr, let pointer, size > 0 else { return nil }
            return Data(bytes: pointer, count: size)
        }
        guard parameter(0) != nil, count > 0, count <= 1024 else { return 16 }
        var maximum: Int?
        // A format may carry several SPSs; the active PPS may select any of them.
        for index in 0..<count {
            guard let nal = parameter(index), let first = nal.first else { return 16 }
            guard avc ? first & 31 == 7 : (first >> 1) & 63 == 33 else { continue }
            let depth = (avc ? h264(nal) : hevc(nal)) ?? 16
            maximum = max(maximum ?? 0, depth)
        }
        return maximum ?? 16
    }

    static func h264(_ nal: Data) -> Int? {
        guard nal.count > 3, nal.first.map({ $0 & 31 }) == 7 else { return nil }
        var r = VideoBitReader(Data(nal.dropFirst()))
        guard let profile = r.read(8), let constraints = r.read(8), let level = r.read(8),
              r.unsignedExpGolomb() != nil else { return nil }
        // Baseline profiles cannot contain B slices.
        if profile == 66 { return 0 }
        if [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].contains(Int(profile)) {
            guard let chroma = r.unsignedExpGolomb(), chroma <= 3 else { return nil }
            if chroma == 3, !r.skip(1) { return nil }
            guard r.unsignedExpGolomb() != nil, r.unsignedExpGolomb() != nil,
                  r.skip(1), let scaling = r.read(1) else { return nil }
            if scaling == 1 {
                for index in 0..<(chroma == 3 ? 12 : 8) {
                    guard let present = r.read(1) else { return nil }
                    if present == 1 {
                        var last = 8, next = 8
                        for _ in 0..<(index < 6 ? 16 : 64) {
                            if next != 0 {
                                guard let delta = r.signedExpGolomb() else { return nil }
                                next = (last + delta % 256 + 256) % 256
                            }
                            if next != 0 { last = next }
                        }
                    }
                }
            }
        }
        guard r.unsignedExpGolomb() != nil, let order = r.unsignedExpGolomb(), order <= 2 else { return nil }
        if order == 0 {
            guard r.unsignedExpGolomb() != nil else { return nil }
        } else if order == 1 {
            guard r.skip(1), r.signedExpGolomb() != nil, r.signedExpGolomb() != nil,
                  let cycle = r.unsignedExpGolomb(), cycle <= 255 else { return nil }
            for _ in 0..<cycle { guard r.signedExpGolomb() != nil else { return nil } }
        }
        guard r.unsignedExpGolomb() != nil, r.skip(1), let width = r.unsignedExpGolomb(),
              let height = r.unsignedExpGolomb(), width < 65536, height < 65536,
              let frameOnly = r.read(1) else { return nil }
        if frameOnly == 0, !r.skip(1) { return nil }
        guard r.skip(1), let crop = r.read(1) else { return nil }
        if crop == 1 { for _ in 0..<4 { guard r.unsignedExpGolomb() != nil else { return nil } } }
        let dpbMB: [Int: Int] = [10:396,11:900,12:2376,13:2376,20:2376,21:4752,22:8100,30:8100,31:18000,
            32:20480,40:32768,41:32768,42:34816,50:110400,51:184320,52:184320,60:696320,61:696320,62:696320]
        let budget = level == 11 && constraints & 0x10 != 0 ? 396 : dpbMB[Int(level)] ?? 696320
        let fallback = min(16, max(1, budget / ((width + 1) * (height + 1) * (frameOnly == 1 ? 1 : 2))))
        guard let vui = r.read(1) else { return nil }
        if vui == 0 { return fallback }
        guard let aspect = r.read(1) else { return nil }
        if aspect == 1 { guard let idc = r.read(8), idc != 255 || r.skip(32) else { return nil } }
        guard let overscan = r.read(1), overscan == 0 || r.skip(1), let signal = r.read(1) else { return nil }
        if signal == 1 { guard r.skip(4), let colour = r.read(1), colour == 0 || r.skip(24) else { return nil } }
        guard let chroma = r.read(1) else { return nil }
        if chroma == 1 { guard r.unsignedExpGolomb() != nil, r.unsignedExpGolomb() != nil else { return nil } }
        guard let timing = r.read(1), timing == 0 || r.skip(65), let nalHRD = r.read(1) else { return nil }
        if nalHRD == 1, !skipHRD(&r) { return nil }
        guard let vclHRD = r.read(1) else { return nil }
        if vclHRD == 1, !skipHRD(&r) { return nil }
        if nalHRD == 1 || vclHRD == 1 { guard r.skip(1) else { return nil } }
        guard r.skip(1), let restriction = r.read(1) else { return nil }
        if restriction == 0 { return fallback }
        guard r.skip(1) else { return nil }
        for _ in 0..<4 { guard r.unsignedExpGolomb() != nil else { return nil } }
        guard let reorder = r.unsignedExpGolomb(), reorder <= 16,
              let buffering = r.unsignedExpGolomb(), buffering <= 16, reorder <= buffering else { return nil }
        return reorder
    }

    static func hevc(_ nal: Data) -> Int? {
        guard nal.count > 2, nal.first.map({ ($0 >> 1) & 63 }) == 33 else { return nil }
        var r = VideoBitReader(Data(nal.dropFirst(2)))
        guard r.skip(4), let layers = r.read(3), layers <= 6, r.skip(1), r.skip(96) else { return nil }
        var flags: [(UInt64, UInt64)] = []
        for _ in 0..<Int(layers) {
            guard let profile = r.read(1), let level = r.read(1) else { return nil }
            flags.append((profile, level))
        }
        if layers > 0, !r.skip((8 - Int(layers)) * 2) { return nil }
        for (profile, level) in flags {
            if profile == 1, !r.skip(88) { return nil }
            if level == 1, !r.skip(8) { return nil }
        }
        guard r.unsignedExpGolomb() != nil, let chroma = r.unsignedExpGolomb(), chroma <= 3 else { return nil }
        if chroma == 3, !r.skip(1) { return nil }
        guard r.unsignedExpGolomb() != nil, r.unsignedExpGolomb() != nil, let crop = r.read(1) else { return nil }
        if crop == 1 { for _ in 0..<4 { guard r.unsignedExpGolomb() != nil else { return nil } } }
        guard r.unsignedExpGolomb() != nil, r.unsignedExpGolomb() != nil, r.unsignedExpGolomb() != nil,
              let ordering = r.read(1) else { return nil }
        var depth = 0
        for _ in (ordering == 1 ? 0 : Int(layers))...Int(layers) {
            guard let buffering = r.unsignedExpGolomb(), buffering < 16,
                  let reorder = r.unsignedExpGolomb(), reorder <= buffering,
                  r.unsignedExpGolomb() != nil else { return nil }
            depth = max(depth, reorder)
        }
        return depth
    }

    private static func skipHRD(_ r: inout VideoBitReader) -> Bool {
        guard let count = r.unsignedExpGolomb(), count <= 31, r.skip(8) else { return false }
        for _ in 0...count {
            guard r.unsignedExpGolomb() != nil, r.unsignedExpGolomb() != nil, r.skip(1) else { return false }
        }
        return r.skip(20)
    }
}
