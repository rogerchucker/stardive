import Foundation
import Observation

/// Owns the app's listening (or scripted) session. The iCTRL service has its own lifetime.
@MainActor @Observable
public final class SessionLifecycle {
    public enum State: String, Sendable {
        case idle, starting, running, stopping
    }

    public private(set) var state = State.idle
    public private(set) var id: UUID?
    @ObservationIgnored private var startup: Task<Void, Never>?
    @ObservationIgnored private var cleanup: (@MainActor () async -> Void)?
    @ObservationIgnored private var shutdown: Task<Void, Never>?

    public init() {}

    /// Check cancellation after each suspension in prepare, before acquiring another resource.
    /// A system permission prompt can outlive cancellation. Its late answer cannot activate a session.
    public func start(
        prepare: @escaping @MainActor (UUID) async throws -> Void,
        failed: @escaping @MainActor (Error) -> Void,
        cleanup: @escaping @MainActor () async -> Void
    ) async {
        guard state == .idle, !Task.isCancelled else { return }
        let token = UUID()
        id = token
        state = .starting
        self.cleanup = cleanup
        let task = Task {
            do {
                try Task.checkCancellation()
                try await prepare(token)
                try Task.checkCancellation()
                guard id == token else { return }
                state = .running
                startup = nil
            } catch {
                guard id == token else { return }
                if !Task.isCancelled, !(error is CancellationError) { failed(error) }
                await stop()
            }
        }
        startup = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            Task { @MainActor in
                if self.id == token, self.state == .starting { await self.stop() }
            }
        }
    }

    /// Invalidate queued callbacks first. Concurrent callers wait for the same cleanup.
    public func stop() async {
        if let shutdown { return await shutdown.value }
        guard let cleanup else { return }
        state = .stopping
        id = nil
        startup?.cancel()
        startup = nil
        self.cleanup = nil
        let task = Task {
            await cleanup()
            shutdown = nil
            state = .idle
        }
        shutdown = task
        await task.value
    }
}
