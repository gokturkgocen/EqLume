import Foundation

/// Awaits `operation`, but stops waiting after `seconds` and answers nil.
///
/// The detection loop reads one source after another, and a read that never comes back
/// freezes everything behind it: the popover keeps showing whatever it showed last, which
/// looks exactly like "it does not know what is playing". An AppleScript read is the usual
/// culprit — `with timeout` bounds one Apple Event, not a script that sends one per tab, and
/// every script shares one serial queue, so a browser that is slow to answer holds up even
/// reads that have nothing to do with it.
///
/// `withTaskGroup` cannot do this: it waits for every child before it returns, and an await
/// parked on a continuation does not notice cancellation. So the two outcomes race, and
/// whichever finishes first resumes the caller. The slow read is abandoned, not cancelled —
/// it finishes on its own and its answer is dropped.
func boundedRead<T: Sendable>(seconds: TimeInterval,
                              _ operation: @escaping @Sendable () async -> T?) async -> T? {
    await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
        let gate = OnceGate()
        Task.detached {
            let value = await operation()
            if gate.claim() { continuation.resume(returning: value) }
        }
        Task.detached {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if gate.claim() { continuation.resume(returning: nil) }
        }
    }
}

/// True for exactly one caller.
private final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if taken { return false }
        taken = true
        return true
    }
}
