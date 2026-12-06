import Foundation
import PAG
import Testing
@testable import PAGHaishinKit

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PAG_TEST_FIXTURE"] != nil))
struct PAGDecoderTests {
    @Test
    func testSingleSourceFrameIsNotRoundedAwayByPreviewRate() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["PAG_TEST_FIXTURE"])
        try await Task.detached {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let file = try #require(data.withUnsafeBytes { pag_file_load($0.baseAddress, $0.count, "") })
            defer { pag_release(UnsafeRawPointer(file)) }
            let fps = pag_layer_get_frame_rate(file)
            #expect(fps > 12)
            pag_file_set_duration(file, Int64((1_000_000 / Double(fps)).rounded()))
            let decoder = try makePAGDecoder(file)
            defer { pag_release(UnsafeRawPointer(decoder)) }
            #expect(pag_decoder_get_num_frames(decoder) == 1)
            let width = Int(pag_decoder_get_width(decoder))
            let height = Int(pag_decoder_get_height(decoder))
            var pixels = Data(count: width * height * 4)
            let success = pixels.withUnsafeMutableBytes {
                pag_decoder_read_frame(decoder, 0, $0.baseAddress, width * 4, pag_color_type_bgra_8888, pag_alpha_type_premultiplied)
            }
            #expect(success)
            #expect(pixels.contains { $0 != 0 })
        }.value
    }
}
