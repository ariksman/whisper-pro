import XCTest
@testable import MeetingCoreVerification

@MainActor
final class MeetingRecorderLifecycleTests: XCTestCase {
    func testPendingFailingFinishCannotBeReplacedAndAllWaitersReceiveError() async throws {
        let lifecycle = MeetingRecorderLifecycle()
        XCTAssertTrue(lifecycle.beginRecording())
        let entered = expectation(description: "finalizer suspended")
        var release: CheckedContinuation<Void, Never>?
        var cleanups = 0
        let task = try XCTUnwrap(lifecycle.beginFinishing(finalize: {
            await withCheckedContinuation { release = $0; entered.fulfill() }
            throw NSError(domain: "SyntheticWriter", code: 42)
        }, cleanup: { cleanups += 1 }))
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertFalse(lifecycle.beginRecording(), "Pending teardown still owns recorder resources")
        let second = try XCTUnwrap(lifecycle.beginFinishing(finalize: {
            XCTFail("Must reuse the existing finalizer")
        }, cleanup: { XCTFail("Must clean up only once") }))
        release?.resume()
        for waiter in [task, second] {
            do { try await waiter.value; XCTFail("Writer finalization failure must propagate") }
            catch { XCTAssertEqual((error as NSError).code, 42) }
        }
        XCTAssertEqual(cleanups, 1)
        XCTAssertTrue(lifecycle.beginRecording(), "Restart is safe only after cleanup")
    }
}
