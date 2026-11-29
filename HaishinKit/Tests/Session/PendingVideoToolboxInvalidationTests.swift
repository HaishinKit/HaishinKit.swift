import Testing
@testable import HaishinKit

@Suite struct PendingVideoToolboxInvalidationTests {
    @Test func requestsDuringNativeWorkAreNotClearedByTheOwner() async {
        let pending = PendingVideoToolboxInvalidation()
        pending.request()
        #expect(pending.consume())
        // A system posting thread signals while the owner is preparing/using a native session.
        await Task.detached { pending.request() }.value
        #expect(pending.consume())
        #expect(!pending.consume())
    }

    @Test func concurrentPostingAndConsumptionRemainCoalesced() async {
        let pending = PendingVideoToolboxInvalidation()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<100 {
                group.addTask { pending.request() }
                group.addTask { _ = pending.consume() }
            }
        }
        pending.request()
        #expect(pending.consume())
        #expect(!pending.consume())
    }
}
