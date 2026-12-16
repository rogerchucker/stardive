import Foundation
import Observation

/// Manages the iCTRL service on this device. URL delivery only opens the runner. Even a
/// successful, authenticated stop acknowledges an intent, so check the listener afterwards.
@MainActor @Observable
public final class RunnerLifecycle {
    public enum State: String, Sendable {
        case unknown, unreachable, starting, reachable, stopping, stopped
    }

    public private(set) var state = State.unknown
    public private(set) var message = ""
    public private(set) var isChecking = false
    public var isBusy: Bool { state == .starting || state == .stopping }
    public var canCancelWait: Bool { polling != nil }

    private let probe: @MainActor () async throws -> Bool
    private let open: @MainActor (URL) async -> Bool
    private let shutdown: @MainActor () async throws -> Bool
    private let pause: @MainActor () async throws -> Void
    private var polling: Task<Void, Never>?
    private var revision = 0

    public convenience init(
        credentials: @escaping @MainActor () -> RunnerCredentials?,
        open: @escaping @MainActor (URL) async -> Bool
    ) {
        let client = RunnerClient(credentials: nil)
        self.init(probe: { try await client.isReachable() }, open: open, shutdown: {
            guard let pairing = credentials() else { return false }
            try await RunnerClient(credentials: pairing).requestShutdown()
            return true
        })
    }

    init(
        probe: @escaping @MainActor () async throws -> Bool,
        open: @escaping @MainActor (URL) async -> Bool,
        shutdown: @escaping @MainActor () async throws -> Bool,
        pause: @escaping @MainActor () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }
    ) {
        self.probe = probe
        self.open = open
        self.shutdown = shutdown
        self.pause = pause
    }

    public func refresh() async {
        guard !isBusy, !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        let check = revision
        do {
            let online = try await probe()
            guard check == revision, !Task.isCancelled else { return }
            if online { state = .reachable }
            else if state != .stopped { state = .unreachable }
            message = ""
        } catch {
            guard check == revision, !Task.isCancelled else { return }
            state = .unknown
            message = "Unable to check iCTRL. Verify the runner on this iPhone and try again."
        }
    }

    /// Pairing or an authenticated session check is stronger evidence than a pending probe.
    public func connected() {
        guard !isBusy else { return }
        revision += 1
        state = .reachable
        message = ""
    }

    public func start() async {
        guard !isBusy, state != .reachable, !Task.isCancelled else { return }
        revision += 1
        state = .starting
        message = "Return to Stardive after iCTRL opens. Unlock the phone if asked."
        guard await open(URL(string: "ictrl://start?callback=stardive://runner")!) else {
            state = .unknown
            message = "Couldn’t open iCTRL. Install the runner IPA and prepare this iPhone with Xcode."
            return
        }
        await waitForChange(starting: true)
    }

    /// Called only after explicit user confirmation. Reserve the transition before awaiting
    /// session cleanup, so a shortcut cannot start a new session during shutdown.
    public func stop(endSession: @MainActor () async -> Void) async {
        guard state == .reachable, !Task.isCancelled else { return }
        revision += 1
        state = .stopping
        message = "Ending the session and stopping iCTRL for all clients…"
        await endSession()
        do {
            let acknowledged = try await shutdown()
            if !acknowledged {
                // Unpaired: the URL only posts a confirmation. Don't wake a stopped service.
                guard try await probe(), await open(URL(string: "ictrl://stop?callback=stardive://runner")!) else {
                    throw RunnerError.notPaired
                }
                message = "Long-press the iCTRL notification and confirm Stop Server on this iPhone."
            }
            await waitForChange(starting: false, acknowledged: acknowledged)
        } catch {
            state = .unknown
            message = "Stop wasn’t confirmed. Check iCTRL or long-press its notification and choose Stop Server."
        }
    }

    /// Cancels verification only. A URL or RPC that already reached iCTRL cannot be recalled.
    public func cancelWait() {
        polling?.cancel()
    }

    private func waitForChange(starting: Bool, acknowledged: Bool = false) async {
        let task = Task {
            defer { polling = nil }
            let attempts = acknowledged ? 5 : 15
            var last: Bool?
            for attempt in 0..<attempts {
                do {
                    if !starting || attempt > 0 { try await pause() }
                    try Task.checkCancellation()
                    let online = try await probe()
                    try Task.checkCancellation()
                    last = online
                    if online == starting {
                        state = online ? .reachable : acknowledged ? .stopped : .unreachable
                        message = ""
                        return
                    }
                } catch {
                    if Task.isCancelled { break }
                    last = nil
                }
            }
            if Task.isCancelled {
                state = .unknown
                message = "Stopped checking. The request may still take effect. Refresh to check iCTRL."
            } else if starting {
                state = last == false ? .unreachable : .unknown
                message = "iCTRL didn’t respond. Unlock the phone, check Developer Mode and reconnect to Xcode after a restart."
            } else {
                state = last == true ? .reachable : .unknown
                message = "Shutdown wasn’t verified. Check the iCTRL notification and refresh."
            }
        }
        polling = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
