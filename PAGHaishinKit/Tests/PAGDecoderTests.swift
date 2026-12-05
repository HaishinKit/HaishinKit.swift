import Foundation
import PAG
import XCTest
@testable import PAGHaishinKit

final class PAGDecoderTests: XCTestCase {
    func testSingleSourceFrameIsNotRoundedAwayByPreviewRate() async throws {
        guard let path = ProcessInfo.processInfo.environment["PAG_TEST_FIXTURE"] else {
            throw XCTSkip("Set PAG_TEST_FIXTURE to a local PAG document; no third-party assets are redistributed.")
        }
        try await Task.detached {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let file = try XCTUnwrap(data.withUnsafeBytes { pag_file_load($0.baseAddress, $0.count, "") })
            defer { pag_release(UnsafeRawPointer(file)) }
            let fps = pag_layer_get_frame_rate(file)
            XCTAssertGreaterThan(fps, 12)
            pag_file_set_duration(file, Int64((1_000_000 / Double(fps)).rounded()))
            let decoder = try makePAGDecoder(file)
            defer { pag_release(UnsafeRawPointer(decoder)) }
            XCTAssertEqual(pag_decoder_get_num_frames(decoder), 1)
            let width = Int(pag_decoder_get_width(decoder))
            let height = Int(pag_decoder_get_height(decoder))
            var pixels = Data(count: width * height * 4)
            let success = pixels.withUnsafeMutableBytes {
                pag_decoder_read_frame(decoder, 0, $0.baseAddress, width * 4, pag_color_type_bgra_8888, pag_alpha_type_premultiplied)
            }
            XCTAssertTrue(success)
            XCTAssertTrue(pixels.contains { $0 != 0 })
        }.value
    }
}
