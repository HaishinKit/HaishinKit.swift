import Foundation

#if os(iOS)
    import UIKit
#endif

// Notification callbacks and native decode actors can run on different threads. The generation
// also catches an in-flight native failure delivered after the app has already become active again.
final class PAGApplicationActivity: @unchecked Sendable {
    struct Snapshot: Equatable, Sendable {
        let isActive: Bool
        let generation: UInt64
    }

    static let shared = PAGApplicationActivity()
    private let lock = NSLock()
    #if os(iOS)
        private var isActive = false
        private var prepared = false
    #else
        private var isActive = true
    #endif
    private var generation: UInt64 = 0
    private var observers: [NSObjectProtocol] = []

    private init() {}

    #if os(iOS)
        @available(iOSApplicationExtension, unavailable)
        @MainActor
        func prepare() {
            guard !prepared else { return }
            // Subscription and the initial state query share one main-actor turn. No UIKit
            // transition can be missed between them, including the first use while inactive.
            let notifications = NotificationCenter.default
            observers = [
                notifications.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: nil) { [weak self] _ in
                    self?.setActive(false)
                },
                notifications.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
                    self?.setActive(true)
                },
            ]
            setActive(UIApplication.shared.applicationState == .active)
            prepared = true
        }
    #endif

    func snapshot() -> Snapshot {
        lock.withLock { Snapshot(isActive: isActive, generation: generation) }
    }

    func setActive(_ value: Bool) {
        lock.withLock {
            guard value != isActive else { return }
            isActive = value
            generation &+= 1
        }
    }

    func checkActive(since earlier: Snapshot? = nil) throws {
        let current = snapshot()
        guard current.isActive, earlier == nil || earlier == current else { throw CancellationError() }
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }
}
