import Foundation

@MainActor
private final class DelayedConnection {
    let started = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let closeCalled = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    var continuation: CheckedContinuation<Void, Error>?
    var connected = false
    var detached = 0
    var closed = 0

    func connect() async throws {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            started.continuation.yield(())
        }
        connected = true // Deliberately ignores Task cancellation, like a native handshake.
    }

    func close() {
        closeCalled.continuation.yield(())
        guard connected else { return }
        connected = false
        closed += 1
    }
}

@main @MainActor
struct ScreenCapturePublishingTests {
    static func main() async {
        await lateHandshakeIsClosedWithoutBlockingStop()
        await oldFailureDoesNotAffectANewAttempt()
        disconnectNotificationsAreScopedToTheirAttempt()
        validateSRTModes()
        print("Publishing stop, late completion/failure, disconnect notification, and SRT endpoint checks passed.")
    }

    private static func lateHandshakeIsClosedWithoutBlockingStop() async {
        let fake = DelayedConnection()
        let attempt = ScreenCapturePublishingAttempt()
        attempt.run({ attempt in
            attempt.setCleanup(detach: { fake.detached += 1 }, close: { fake.close() })
            try await fake.connect()
        }, failed: { _ in preconditionFailure("Canceled attempt must not report failure") })
        let worker = attempt.task!
        var starts = fake.started.stream.makeAsyncIterator()
        await starts.next()
        await attempt.stop().value
        var closes = fake.closeCalled.stream.makeAsyncIterator()
        await closes.next()
        precondition(fake.detached == 1 && fake.closed == 0 && fake.continuation != nil)
        // A new attempt need not wait for the old connection to resolve.
        let replacement = ScreenCapturePublishingAttempt()
        precondition(replacement.isActive && !attempt.isActive)
        fake.continuation?.resume()
        fake.continuation = nil
        await worker.value
        precondition(fake.closed == 1 && !fake.connected && fake.detached == 2)
        precondition(replacement.isActive)
    }

    private static func oldFailureDoesNotAffectANewAttempt() async {
        let fake = DelayedConnection()
        let old = ScreenCapturePublishingAttempt()
        var errors = 0
        old.run({ _ in try await fake.connect() }, failed: { _ in errors += 1 })
        let worker = old.task!
        var starts = fake.started.stream.makeAsyncIterator()
        await starts.next()
        await old.stop().value
        let current = ScreenCapturePublishingAttempt()
        fake.continuation?.resume(throwing: URLError(.cancelled))
        fake.continuation = nil
        await worker.value
        precondition(errors == 0 && current.isActive)
    }

    private static func disconnectNotificationsAreScopedToTheirAttempt() {
        let old = ScreenCapturePublishingAttempt()
        var state = "publishing"
        old.onDisconnect = { state = "closed"; old.stop() }
        old.didDisconnect() // SRT may notify only this callback, without a ready-state update.
        precondition(state == "closed" && !old.isActive)
        let current = ScreenCapturePublishingAttempt()
        current.onDisconnect = { state = "closed" }
        state = "publishing"
        old.didDisconnect()
        precondition(state == "publishing")
        current.didDisconnect()
        precondition(state == "closed")
    }

    private static func validateSRTModes() {
        for text in ["srt://example.com:8890", "srt://example.com?mode=caller", "srt://example.com?mode=client&adapter=0.0.0.0", "https://example.com/whip", "srt://example.com?streamid=#!::u=sample&mode=caller"] {
            precondition((try? ScreenCaptureEndpoint.validate(URL(string: text)!)) != nil)
        }
        for text in ["srt://:8890", "srt://example.com?mode=listener", "srt://example.com?mode=server", "srt://example.com?mode=rendezvous", "srt://example.com?adapter=0.0.0.0", "srt://example.com?mode=listener&mode", "srt://example.com?mode=listener&mode=", "srt://example.com?streamid=#!::u=sample&mode=listener", "srt://example.com?mode=%63aller&adapter=0.0.0.0", "srt://example.com?"] {
            do { try ScreenCaptureEndpoint.validate(URL(string: text)!); preconditionFailure("Must reject non-caller SRT") }
            catch { }
        }
    }
}
