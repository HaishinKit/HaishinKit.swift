import Foundation
import Testing
@testable import RTMPHaishinKit

@Suite struct RTMPBufferTimeTests {
    @Test func durationIsExplicitAndRejectsInvalidValues() async throws {
        let stream = RTMPStream(connection: RTMPConnection())
        #expect(await stream.bufferTime == 0)
        try await stream.setBufferTime(0.3)
        #expect(await stream.bufferTime == 0.3)
        for invalid in [-1.0, 1.001, 300, .greatestFiniteMagnitude, .infinity, -.infinity, .nan] {
            do {
                try await stream.setBufferTime(invalid)
                Issue.record("Invalid buffer duration was accepted")
            } catch RTMPStream.Error.invalidBufferTime {
                #expect(await stream.bufferTime == 0.3)
            }
        }
        try await stream.setBufferTime(0)
        #expect(await stream.bufferTime == 0)
    }
}
