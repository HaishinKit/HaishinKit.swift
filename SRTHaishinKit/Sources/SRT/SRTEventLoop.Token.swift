extension SRTEventLoop {
    // Prevents a late cancellation from resuming a newer waiter on the same socket.
    final class Token: Sendable {}
}
