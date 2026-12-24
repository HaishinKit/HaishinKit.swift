import Foundation

/// Owns one publishing attempt, including cleanup after an uncooperative handshake.
@MainActor
final class ScreenCapturePublishingAttempt {
    private(set) var isActive = true
    private(set) var task: Task<Void, Never>?
    var onDisconnect: (() -> Void)?
    var observer: Task<Void, Never>?
    private var detach: (() async -> Void)?
    private var close: (() async -> Void)?
    private var removal: Task<Void, Never>?

    func setCleanup(detach: @escaping () async -> Void, close: @escaping () async -> Void) {
        self.detach = detach
        self.close = close
    }

    func run(_ operation: @escaping (ScreenCapturePublishingAttempt) async throws -> Void,
             failed: @escaping (Error) -> Void) {
        task = Task {
            do { try await operation(self) }
            catch { if isActive { failed(error) } }
            // Cancellation of StreamSession.connect is not guaranteed to abort a handshake.
            // Close this exact session again when a stopped attempt eventually settles.
            if !isActive {
                await detach?()
                await close?()
            }
            task = nil
        }
    }

    func didDisconnect() {
        guard isActive else { return }
        onDisconnect?()
    }

    @discardableResult
    func stop() -> Task<Void, Never> {
        if let removal { return removal }
        isActive = false
        task?.cancel()
        observer?.cancel()
        observer = nil
        let detach = detach
        let close = close
        let removal = Task { if let detach { await detach() } }
        self.removal = removal
        // Neither an unfinished handshake nor a remote DELETE blocks the screen's stop UI.
        Task { await removal.value; await close?() }
        return removal
    }
}
