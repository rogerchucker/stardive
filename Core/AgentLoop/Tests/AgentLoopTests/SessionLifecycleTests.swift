import XCTest
@testable import AgentLoop

final class SessionLifecycleTests: XCTestCase {
    @MainActor
    func testCancelledPermissionResultCannotRestartOrOverwriteANewSession() async {
        let session = SessionLifecycle()
        let prompts = Log<UUID>()
        let permission = Gate()
        var cleanups = 0
        let start = Task {
            await session.start { id in
                prompts.append(id)
                _ = await permission.opened(honouringCancellation: false)
                throw FakeFailure("late permission answer")
            } failed: { _ in XCTFail("A cancelled session reported an error") }
              cleanup: { cleanups += 1 }
        }
        await eventually("permission prompt") { prompts.count == 1 }
        XCTAssertEqual(session.state, .starting)
        await session.start { _ in XCTFail("duplicate startup") } failed: { _ in XCTFail() } cleanup: { XCTFail() }
        await session.stop()
        XCTAssertEqual(session.state, .idle)
        XCTAssertNil(session.id)
        XCTAssertEqual(cleanups, 1)

        await session.start { id in prompts.append(id) } failed: { _ in XCTFail() } cleanup: { cleanups += 1 }
        permission.open()
        await start.value
        XCTAssertEqual(session.state, .running)
        XCTAssertEqual(session.id, prompts.values.last)
        XCTAssertNotEqual(session.id, prompts.values.first)
        await session.stop()
        XCTAssertEqual(cleanups, 2)
    }

    @MainActor
    func testFailureCleansUpExactlyOnceAndTeardownBlocksReentry() async {
        let session = SessionLifecycle()
        let cleaning = Log<Void>()
        let gate = Gate()
        var errors = [String]()
        let start = Task {
            await session.start { _ in throw FakeFailure("pairing denied") }
                failed: { errors.append($0.localizedDescription) }
                cleanup: { cleaning.append(()); _ = await gate.opened() }
        }
        await eventually("cleanup") { cleaning.count == 1 }
        XCTAssertEqual(errors, ["pairing denied"])
        XCTAssertEqual(session.state, .stopping)
        await session.start { _ in XCTFail("overlapping cleanup") } failed: { _ in XCTFail() } cleanup: { XCTFail() }
        let secondStop = Task { await session.stop() }
        gate.open()
        await secondStop.value
        await start.value
        await session.stop()
        XCTAssertEqual(cleaning.count, 1)
        XCTAssertEqual(session.state, .idle)
    }

    func testShutdownCancelsConfirmationAndRejectsLateSpeechAndDebugCommands() async {
        let h = Harness(screen: Screens.compose, manualClock: true)
        h.model.reply(steps: [.emit(.tap(element: 2)), .stayOpen])
        await h.say("send it")
        await h.status("countdown") { $0.countdown == 3 }
        await h.loop.shutdown()
        await eventually("stream cancellation") { h.model.cancelledCalls.count == 1 }
        h.clock.advance(by: 10)
        await h.hear("open Safari")
        await h.say("home")
        await h.say("open Safari")
        await h.loop.stop()
        await h.loop.shutdown()
        XCTAssertEqual(h.clock.sleeperCount, 0)
        XCTAssertTrue(h.phone.started.values.isEmpty)
        XCTAssertEqual(h.model.requests.count, 1)
        XCTAssertEqual(h.phone.looks.count, 1)
    }

    func testShutdownDuringObservationDiscardsLatePhoneResult() async {
        let h = Harness()
        let gate = Gate()
        h.phone.holdObserves(at: gate)
        await h.hear("open")
        await eventually("glance") { h.phone.looks.count == 1 }
        await h.say("open Maps")
        let end = Task { await h.loop.shutdown() }
        // The observation ignores cancellation. Let it complete after shutdown begins.
        await eventually("glance cancellation") { h.phone.cancelledLooks.count == 1 }
        gate.open()
        await end.value
        XCTAssertEqual(h.model.requests.count, 0)
        XCTAssertTrue(h.phone.started.values.isEmpty)
    }

    func testShutdownCancelsAnInFlightTouchAndDiscardsQueuedActions() async {
        let h = Harness(screen: Screens.calculator)
        h.phone.holdPerforms(at: Gate(), honouringCancellation: true)
        h.model.reply(steps: [.emit(.tap(element: 2)), .emit(.tap(element: 3)), .stayOpen])
        await h.say("press seven eight")
        await eventually("the first touch") { h.phone.started.count == 1 }
        await h.loop.shutdown()
        await eventually("the model stream to close") { h.model.cancelledCalls.values == [0] }
        XCTAssertEqual(h.phone.started.values, [.tap(element: 2)])
        XCTAssertTrue(h.phone.performed.values.isEmpty)
    }
}
