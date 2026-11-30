import Foundation
import HaishinKit
@testable import SRTHaishinKit
import Testing

@Suite actor SRTStreamTests {
    @Test func activePlaybackRejectsBufferChangesUntilStopped() async throws {
        let listener = SRTConnection()
        let connection = SRTConnection()
        let accepting = Task { try await listener.connect(URL(string: "srt://:10002")) }
        do {
            for _ in 0..<100 where await listener.uri == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            try await connection.connect(URL(string: "srt://127.0.0.1:10002?conntimeo=1000&rcvtimeo=2000"))
            try await accepting.value
            let stream = SRTStream(connection: connection)
            try await stream.setBufferTime(0.3)
            await stream.play()
            #expect(await stream.readyState == .playing)
            do {
                try await stream.setBufferTime(0.8)
                Issue.record("Active playback accepted a buffer change")
            } catch SRTStream.Error.invalidState {
                #expect(await stream.bufferTime == 0.3)
            }
            await stream.close()
            try await stream.setBufferTime(0.8)
            #expect(await stream.bufferTime == 0.8)
        } catch {
            await listener.close()
            await connection.close()
            accepting.cancel()
            throw error
        }
        await listener.close()
        await connection.close()
    }

    @Test func bufferTimeValidatesDurationAndPreservesTheAcceptedValue() async throws {
        let stream = SRTStream(connection: .init())
        #expect(await stream.bufferTime == 0)
        try await stream.setBufferTime(0.3)
        #expect(await stream.bufferTime == 0.3)
        for invalid in [-1.0, 1.001, 300, .greatestFiniteMagnitude, .infinity, -.infinity, .nan] {
            do {
                try await stream.setBufferTime(invalid)
                Issue.record("Invalid duration accepted")
            } catch SRTStream.Error.invalidBufferTime {
                #expect(await stream.bufferTime == 0.3)
            }
        }
        try await stream.setBufferTime(1)
        #expect(await stream.bufferTime == 1)
        try await stream.setBufferTime(0)
        #expect(await stream.bufferTime == 0)
    }

    @Test func unsupportedAudioCodec() async {
        await #expect(throws: SRTStream.Error.unsupportedCodec.self) {
            let stream = SRTStream(connection: .init())
            var audio = AudioCodecSettings()
            audio.format = .opus
            try await stream.setAudioSettings(audio)
        }
    }
}
