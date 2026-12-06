import Foundation
import Testing

@testable import PAGHaishinKit

struct PAGInputValidationTests {
    @Test
    func emptyDataReportsInvalidDataRatherThanCapacity() async throws {
        for (data, message) in [
            (Data(), "The selected file is not a supported PAG animation."),
            (Data(count: 16 * 1024 * 1024 + 1), "The PAG file exceeds the 16 MiB sample limit."),
        ] {
            do {
                _ = try await Task.detached { try PAGDecoder(data: data) }.value
                Issue.record("Invalid PAG input must be rejected")
            } catch {
                #expect(error.localizedDescription == message)
            }
        }
    }
}
