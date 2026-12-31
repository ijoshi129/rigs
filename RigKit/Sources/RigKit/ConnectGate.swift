import Foundation

/// Holds the one caller that is waiting for a link to open, and makes sure
/// it is resumed exactly once: by success, by failure, by its own timeout,
/// or by a newer attempt taking over.
///
/// Every attempt gets a token from `begin()`. Anything that belongs to an
/// older token (a late timeout, a second wait) is ignored, so a superseded
/// attempt can neither be left hanging nor disturb the one that replaced it.
public final class ConnectGate: @unchecked Sendable {
    private let lock = NSLock()
    private var token = 0
    private var waiter: (token: Int, continuation: CheckedContinuation<Void, any Error>)?
    private var timer: Task<Void, Never>?

    public init() {}

    /// The newest attempt's token.
    public var current: Int { lock.withLock { token } }

    public func isCurrent(_ t: Int) -> Bool { lock.withLock { t == token } }

    /// True while an attempt is suspended in `wait`.
    public var isWaiting: Bool { lock.withLock { waiter != nil } }

    /// Starts a new attempt. Whoever was waiting is resumed with
    /// `CancellationError`, and every older token goes stale.
    @discardableResult
    public func begin() -> Int {
        let (t, old) = lock.withLock { () -> (Int, CheckedContinuation<Void, any Error>?) in
            token += 1
            return (token, take())
        }
        old?.resume(throwing: CancellationError())
        return t
    }

    /// Ends the current attempt without starting another.
    public func cancel() { begin() }

    /// Suspends until `open()` or `fail(_:)`, the timeout, or a newer attempt.
    /// A stale token throws `CancellationError` at once. `onWaiting` runs
    /// after the waiter is in place: start the connection there, so its
    /// callback cannot arrive before anyone is listening.
    ///
    /// Runs on the caller's actor, so `onWaiting` is called there, in line.
    public func wait(_ t: Int, timeout: Duration? = nil, isolation: isolated (any Actor)? = #isolation,
                     onWaiting: () -> Void = {}) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            let accepted: Bool = lock.withLock {
                guard t == token, waiter == nil else { return false }
                waiter = (t, c)
                if let timeout {
                    timer = Task { [weak self] in
                        try? await Task.sleep(for: timeout)
                        guard !Task.isCancelled else { return }
                        self?.expire(t)
                    }
                }
                return true
            }
            if accepted { onWaiting() } else { c.resume(throwing: CancellationError()) }
        }
    }

    /// The link is up. Returns false when nobody was waiting.
    @discardableResult
    public func open() -> Bool {
        guard let c = lock.withLock({ take() }) else { return false }
        c.resume()
        return true
    }

    /// The link failed to open. Returns false when nobody was waiting.
    @discardableResult
    public func fail(_ error: any Error) -> Bool {
        guard let c = lock.withLock({ take() }) else { return false }
        c.resume(throwing: error)
        return true
    }

    private func expire(_ t: Int) {
        let c: CheckedContinuation<Void, any Error>? = lock.withLock {
            guard waiter?.token == t else { return nil }
            return take()
        }
        c?.resume(throwing: RigKitError.timeout)
    }

    /// Call with the lock held.
    private func take() -> CheckedContinuation<Void, any Error>? {
        let c = waiter?.continuation
        waiter = nil
        timer?.cancel()
        timer = nil
        return c
    }
}
