import XCTest
@testable import RunnerClient

final class RunnerLifecycleTests: XCTestCase {
    func testReadOnlyProbeAndExactPairedShutdownRequest() async throws {
        let runner = try await FakeRunner { _ in .result(["stopping": true]) }
        defer { runner.stop() }
        let client = runner.client()
        let online = try await RunnerClient(port: runner.port, credentials: nil).isReachable()
        XCTAssertTrue(online)
        XCTAssertTrue(runner.calls.isEmpty)
        XCTAssertTrue(runner.pairings.isEmpty)
        try await client.requestShutdown()
        XCTAssertEqual(runner.calls, [.init("config", ["stop_server": true])])
    }

    func testAnUnacknowledgedShutdownFailsWithoutRetry() async throws {
        let runner = try await FakeRunner { _ in .result(["stopping": false]) }
        defer { runner.stop() }
        do {
            try await runner.client().requestShutdown()
            XCTFail("Server did not acknowledge")
        } catch RunnerError.invalidResponse {}
        XCTAssertEqual(runner.calls.count, 1)
    }

    @MainActor
    func testMissingRunnerShowsRecoveryWithoutStartingASessionOrPolling() async {
        let runner = RunnerLifecycle(probe: { XCTFail("No URL handler"); return true },
                                     open: { _ in false }, shutdown: { XCTFail(); return true }, pause: {})
        await runner.start()
        XCTAssertEqual(runner.state, .unknown)
        XCTAssertFalse(runner.isBusy)
        XCTAssertTrue(runner.message.contains("Install"))
    }

    @MainActor
    func testOpeningAndAcknowledgingAreNotProofOfStateChange() async {
        var launches: [URL] = []
        var events: [String] = []
        var online = false
        let runner = RunnerLifecycle(probe: { online }, open: { launches.append($0); return true },
                                     shutdown: { events.append("stop"); return true }, pause: {})
        await runner.start()
        XCTAssertEqual(runner.state, .unreachable)
        XCTAssertFalse(runner.message.isEmpty)
        XCTAssertEqual(launches.first?.absoluteString, "ictrl://start?callback=stardive://runner")
        online = true
        await runner.refresh()
        await runner.start()
        XCTAssertEqual(launches.count, 1)
        await runner.stop { events.append("end session") }
        XCTAssertEqual(events, ["end session", "stop"])
        XCTAssertEqual(runner.state, .reachable)
        XCTAssertFalse(runner.message.isEmpty)
    }

    @MainActor
    func testPairedStopWaitsForListenerToCloseAndCanRestart() async {
        var checks = [true, true, false, false, true]
        let runner = RunnerLifecycle(probe: { checks.removeFirst() }, open: { _ in true },
                                     shutdown: { true }, pause: {})
        await runner.refresh()
        await runner.stop {
            XCTAssertEqual(runner.state, .stopping)
            await runner.stop { XCTFail("duplicate stop") }
            await runner.start()
            XCTAssertEqual(runner.state, .stopping)
        }
        XCTAssertEqual(runner.state, .stopped)
        await runner.start()
        XCTAssertEqual(runner.state, .reachable)
        XCTAssertTrue(checks.isEmpty)
    }

    @MainActor
    func testUnpairedStopRequiresNotificationAndTimeoutDoesNotCountAsStopped() async {
        var opened: URL?
        let runner = RunnerLifecycle(probe: {
            if opened != nil { throw URLError(.timedOut) }
            return true
        }, open: { opened = $0; return true }, shutdown: { false }, pause: {})
        runner.connected()
        await runner.stop {}
        XCTAssertEqual(opened?.absoluteString, "ictrl://stop?callback=stardive://runner")
        XCTAssertEqual(runner.state, .unknown)
        XCTAssertFalse(runner.message.isEmpty)
    }

    @MainActor
    func testStopFailureDoesNotRetryOrOpenUnpairedURL() async {
        var attempts = 0
        let runner = RunnerLifecycle(probe: { true }, open: { _ in XCTFail(); return true }, shutdown: {
            attempts += 1
            throw RunnerError.timeout(method: "config", seconds: 5)
        }, pause: {})
        runner.connected()
        await runner.stop {}
        XCTAssertEqual(runner.state, .unknown)
        XCTAssertEqual(attempts, 1)
        XCTAssertTrue(runner.message.contains("Stop Server"))
    }

    @MainActor
    func testCancellingADelayedProbeDiscardsItsLateSuccess() async {
        let (waiting, ready) = AsyncStream<Void>.makeStream()
        let (results, send) = AsyncStream<Bool>.makeStream()
        var launches = 0
        let runner = RunnerLifecycle(probe: {
            ready.yield(())
            for await value in results { return value }
            return true
        }, open: { _ in launches += 1; return true }, shutdown: { true }, pause: {})
        let start = Task { await runner.start() }
        for await _ in waiting { break }
        await runner.start()
        await runner.refresh()
        XCTAssertEqual(launches, 1)
        runner.cancelWait()
        send.yield(true)
        await start.value
        XCTAssertEqual(runner.state, .unknown)
        XCTAssertFalse(runner.isBusy)
        XCTAssertFalse(runner.canCancelWait)
    }
}
