import Foundation
import XCTest
@testable import MeetingCoreVerification

@MainActor
private final class StartGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<Void, Never>?
    func block() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            arrival?.resume()
            arrival = nil
        }
    }
    func waitForArrival() async {
        if continuation != nil { return }
        await withCheckedContinuation { arrival = $0 }
    }
    func open() { continuation?.resume(); continuation = nil }
}

@MainActor
final class DictationStartBoundaryTests: XCTestCase {
    // The live engine cannot be initialized safely here: Recorder.init prepares
    // hardware, and transcript recovery can write the clipboard. Check the
    // wiring as well as executing the exact production ownership boundary below.
    func testEngineReservesBeforeDeferralForEveryStartFunnel() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Whisper Pro/Transcription/Engine/WhisperProEngine.swift"))
        let reserve = try XCTUnwrap(source.range(of: "recordingStartBoundary.reserve("))
        let permission = try XCTUnwrap(source.range(of: "requestRecordPermission {"))
        let reset = try XCTUnwrap(source.range(of: "let canContinueAssistantSession ="))
        XCTAssertLessThan(reserve.lowerBound, permission.lowerBound)
        XCTAssertLessThan(reserve.lowerBound, reset.lowerBound)
        let start = try XCTUnwrap(source.range(of: "self.recordingState = .starting"))
        XCTAssertLessThan(start.lowerBound, permission.lowerBound)
        let cancel = try XCTUnwrap(source.range(of: "if recordingState == .starting"))
        let stop = try XCTUnwrap(source.range(of: "if recordingState == .recording"))
        XCTAssertLessThan(cancel.lowerBound, reserve.lowerBound)
        XCTAssertLessThan(stop.lowerBound, reserve.lowerBound)
        XCTAssertEqual(source.components(separatedBy: "recorder.startRecording(toOutputFile:").count - 1, 1)
        XCTAssertTrue(source.contains("recordingStartBoundary.acquire(startID, start: {"))
        let composition = try String(contentsOf: root.appendingPathComponent("Whisper Pro/WhisperPro.swift"))
        XCTAssertTrue(composition.contains("engine.meetingActivityProvider ="))
        XCTAssertTrue(composition.contains("engine?.isDictationBusyForMeetingGate"))
    }

    func testReservationIsBusyBeforeAnyDeferredCallbackRuns() throws {
        let boundary = DictationStartBoundary()
        _ = try XCTUnwrap(boundary.reserve(isIdle: true))
        XCTAssertTrue(boundary.isBusy)
        XCTAssertNil(boundary.reserve(isIdle: true))
        XCTAssertEqual(RecordingModeStartPolicy.decideStart(for: .meeting,
            isDictationActive: boundary.isBusy, isMeetingActive: false), .refusedOtherModeActive(.dictation))
    }

    func testCancelledDeferredCallbackCannotAcquireOrClearNewerStart() async throws {
        let boundary = DictationStartBoundary()
        let old = try XCTUnwrap(boundary.reserve(isIdle: true))
        boundary.cancel() // cancellation/permission denial is allowed even if a meeting is busy
        let current = try XCTUnwrap(boundary.reserve(isIdle: true))
        var starts = 0
        let acquired = try await boundary.acquire(old, start: { starts += 1 }, stopAbandoned: {})
        boundary.release(old)
        XCTAssertFalse(acquired)
        XCTAssertEqual(starts, 0)
        XCTAssertEqual(boundary.activeID, current)
    }

    func testMeetingIsRecheckedAtActualRecorderAcquisition() async throws {
        let boundary = DictationStartBoundary()
        var meeting = false
        boundary.meetingIsBusy = { meeting }
        let id = try XCTUnwrap(boundary.reserve(isIdle: true))
        meeting = true // changes while deferred permission/provider preparation is pending
        var starts = 0
        let acquired = try await boundary.acquire(id, start: { starts += 1 }, stopAbandoned: {})
        XCTAssertFalse(acquired)
        XCTAssertEqual(starts, 0)
        boundary.release(id)
        XCTAssertFalse(boundary.isBusy)
    }

    func testCancelledAcquisitionBlocksReplacementUntilAbandonedRecorderStops() async throws {
        let boundary = DictationStartBoundary()
        let id = try XCTUnwrap(boundary.reserve(isIdle: true))
        let gate = StartGate()
        var stopped = 0
        let pending = Task { @MainActor in
            try await boundary.acquire(id, start: { await gate.block() }, stopAbandoned: { stopped += 1 })
        }
        await gate.waitForArrival()
        boundary.cancel()
        XCTAssertTrue(boundary.isBusy)
        XCTAssertNil(boundary.reserve(isIdle: true))
        gate.open()
        let acquired = try await pending.value
        XCTAssertFalse(acquired)
        XCTAssertEqual(stopped, 1)
        XCTAssertFalse(boundary.isBusy)
        XCTAssertNotNil(boundary.reserve(isIdle: true))
    }

    func testFailingAbandonedAcquisitionDrainsBeforeReplacement() async throws {
        let boundary = DictationStartBoundary()
        let id = try XCTUnwrap(boundary.reserve(isIdle: true))
        let start = StartGate()
        var stops = 0
        let pending = Task { @MainActor in
            try await boundary.acquire(id, start: {
                await start.block()
                throw NSError(domain: "FakeRecorder", code: 9)
            }, stopAbandoned: { stops += 1 })
        }
        await start.waitForArrival()
        boundary.cancel()
        start.open()
        do {
            let acquired = try await pending.value
            XCTAssertFalse(acquired)
        } catch { XCTFail("A stale start error must not reach cleanup for a newer session: \(error)") }
        XCTAssertEqual(stops, 1)
        XCTAssertFalse(boundary.isBusy)
        XCTAssertNotNil(boundary.reserve(isIdle: true))
    }

    func testReplacementWaitsForAbandonedStopToFinish() async throws {
        let boundary = DictationStartBoundary()
        let id = try XCTUnwrap(boundary.reserve(isIdle: true))
        let start = StartGate()
        let stop = StartGate()
        let pending = Task { @MainActor in
            try await boundary.acquire(id, start: { await start.block() }, stopAbandoned: { await stop.block() })
        }
        await start.waitForArrival()
        boundary.cancel()
        start.open()
        await stop.waitForArrival()
        XCTAssertTrue(boundary.isBusy)
        XCTAssertNil(boundary.reserve(isIdle: true))
        stop.open()
        let acquired = try await pending.value
        XCTAssertFalse(acquired)
        XCTAssertNotNil(boundary.reserve(isIdle: true))
    }

    func testCurrentAcquisitionErrorPreservesOwnershipForItsOwnCleanup() async throws {
        let boundary = DictationStartBoundary()
        let id = try XCTUnwrap(boundary.reserve(isIdle: true))
        var stopped = false
        do {
            _ = try await boundary.acquire(id, start: { throw NSError(domain: "Expected", code: 7) },
                                           stopAbandoned: { stopped = true })
            XCTFail("Current recorder errors must propagate")
        } catch { XCTAssertEqual((error as NSError).code, 7) }
        XCTAssertFalse(stopped)
        XCTAssertEqual(boundary.activeID, id)
        boundary.release(id)
        XCTAssertFalse(boundary.isBusy)
    }

    func testBusyEngineCannotReserveAndCancellationIsNeverMeetingGated() throws {
        let boundary = DictationStartBoundary()
        XCTAssertNil(boundary.reserve(isIdle: false))
        _ = try XCTUnwrap(boundary.reserve(isIdle: true))
        boundary.meetingIsBusy = { true }
        boundary.cancel()
        XCTAssertNil(boundary.activeID)
        XCTAssertFalse(boundary.isBusy)
    }

    func testSharedStartBoundaryRefusesMeetingBeforeCallingRecorder() async throws {
        let boundary = DictationStartBoundary()
        boundary.meetingIsBusy = { true }
        var starts = 0
        let id = boundary.reserve(isIdle: true)
        if let id {
            _ = try await boundary.acquire(id, start: { starts += 1 }, stopAbandoned: {})
        }
        XCTAssertNil(id)
        XCTAssertEqual(starts, 0)
        XCTAssertFalse(boundary.isBusy)
    }
}
