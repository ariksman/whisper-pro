import AVFoundation
import SwiftData
import XCTest
@testable import MeetingCoreVerification

@MainActor
private final class Gate {
    private var arrival: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?
    private var arrived = false
    func wait() async {
        await withCheckedContinuation { continuation in
            release = continuation
            arrived = true
            arrival?.resume()
            arrival = nil
        }
    }
    func waitForArrival() async {
        if arrived { return }
        await withCheckedContinuation { arrival = $0 }
    }
    func open() { release?.resume(); release = nil }
}

@MainActor
private final class FakeRecorder: IOSMeetingRecording {
    var onError: (@MainActor (Error) async -> Void)?
    var starts = 0
    var finishes = 0
    var finishError: Error?
    var finishImmediately = false
    var startError: Error?
    let finishGate = Gate()
    func start(in directory: URL) throws {
        starts += 1
        // Synthetic PCM only: AVAudioFile never creates an audio engine/device.
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160)!
        buffer.frameLength = 160
        buffer.floatChannelData![0].initialize(repeating: 0, count: 160)
        let file = try AVAudioFile(forWriting: directory.appendingPathComponent("mic-000.wav"),
                                   settings: format.settings)
        try file.write(from: buffer)
        if let startError { throw startError }
    }
    func finishRecording() async throws {
        finishes += 1
        if !finishImmediately { await finishGate.wait() }
        if let finishError { throw finishError }
    }
}

private final class FakeClient: IOSMeetingClient {
    let transcriptionModel = "fake-transcription"
    let summaryModel = "fake-summary"
    var transcriptions = 0
    var summaries = 0
    var transcriptionGate: Gate?
    var summaryGate: Gate?
    func transcribe(audioURL: URL) async throws -> [GroqMeetingClient.TranscriptionSegment] {
        transcriptions += 1
        await transcriptionGate?.wait()
        return [.init(start: 0, end: 0.01, text: "Synthetic test")]
    }
    func generateSummary(transcript: [MeetingUtterance], title: String) async throws -> String {
        summaries += 1
        await summaryGate?.wait()
        return "Synthetic summary"
    }
}

@MainActor
final class IOSMeetingSessionTests: XCTestCase {
    private func fixture(permission: @escaping () async -> Bool = { true }) throws
        -> (IOSMeetingSession, FakeRecorder, FakeClient, ModelContainer, URL) {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/test-fixtures/" + UUID().uuidString)
        let container = try ModelContainer(for: MeetingNote.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let recorder = FakeRecorder()
        let client = FakeClient()
        let session = IOSMeetingSession(modelContext: container.mainContext, client: client,
            recorder: recorder, rootDirectory: root, requestPermission: permission)
        return (session, recorder, client, container, root)
    }

    func testAllEntrypointsStayExcludedThroughTranscriptionAndSummary() async throws {
        let (session, recorder, client, container, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: root); withExtendedLifetime(container) {} }
        let transcription = Gate()
        let summary = Gate()
        client.transcriptionGate = transcription
        client.summaryGate = summary
        recorder.finishImmediately = true
        await session.start()
        let original = try XCTUnwrap(session.activeNote)
        let retained = MeetingNote(title: "Other", status: .failed, audioDirectoryPath: original.audioDirectoryPath)
        container.mainContext.insert(retained)
        let stop = Task { await session.stop() }
        await transcription.waitForArrival()
        XCTAssertEqual(session.status, .transcribing)
        await session.start()
        await session.retry(for: retained)
        await session.regenerateSummary(for: retained)
        XCTAssertEqual(recorder.starts, 1)
        XCTAssertEqual(client.transcriptions, 1)
        XCTAssertEqual(client.summaries, 0)
        XCTAssertTrue(session.activeNote === original)
        transcription.open()
        await summary.waitForArrival()
        XCTAssertEqual(session.status, .summarizing)
        await session.start()
        await session.retry(for: retained)
        await session.regenerateSummary(for: retained)
        XCTAssertEqual(recorder.starts, 1)
        XCTAssertEqual(client.transcriptions, 1)
        XCTAssertEqual(client.summaries, 1)
        XCTAssertTrue(session.activeNote === original)
        summary.open()
        await stop.value
        XCTAssertEqual(original.status, .done)
        XCTAssertNil(original.audioDirectoryPath)
    }

    func testCancelledPermissionTaskNeverOpensRecorderAndReleasesClaim() async throws {
        let gate = Gate()
        var requests = 0
        let (session, recorder, _, container, root) = try fixture {
            requests += 1
            if requests == 1 { await gate.wait() }
            return true
        }
        defer { try? FileManager.default.removeItem(at: root); withExtendedLifetime(container) {} }
        let start = Task { await session.start() }
        await gate.waitForArrival()
        start.cancel()
        gate.open()
        await start.value
        XCTAssertEqual(recorder.starts, 0)
        XCTAssertNil(session.activeNote)
        await session.start()
        XCTAssertEqual(recorder.starts, 1)
        recorder.finishImmediately = true
        await session.stop()
    }

    func testDeniedPermissionDoesNotCreateAudioAndAllowsAnotherAttempt() async throws {
        var requests = 0
        let (session, recorder, _, container, root) = try fixture {
            requests += 1
            return requests > 1
        }
        defer { try? FileManager.default.removeItem(at: root); withExtendedLifetime(container) {} }
        await session.start()
        XCTAssertEqual(session.status, .failed)
        XCTAssertEqual(recorder.starts, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        await session.start()
        XCTAssertTrue(session.isRecording)
        XCTAssertEqual(recorder.starts, 1)
        recorder.finishImmediately = true
        await session.stop()
    }

    func testFinishFailurePreservesAudioAndNeverTranscribes() async throws {
        let (session, recorder, client, container, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: root); withExtendedLifetime(container) {} }
        recorder.finishError = NSError(domain: "SyntheticWriter", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Synthetic WAV header failure"])
        await session.start()
        let note = try XCTUnwrap(session.activeNote)
        let path = try XCTUnwrap(note.audioDirectoryPath)
        let stop = Task { await session.stop() }
        await recorder.finishGate.waitForArrival()
        recorder.finishGate.open()
        await stop.value
        XCTAssertEqual(note.status, .failed)
        XCTAssertEqual(session.status, .failed)
        XCTAssertEqual(session.errorMessage, "Synthetic WAV header failure")
        XCTAssertEqual(note.audioDirectoryPath, path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path + "/mic-000.wav"))
        XCTAssertEqual(client.transcriptions, 0)
        XCTAssertEqual(client.summaries, 0)
    }

    func testRetryAndRegenerateCannotEnterWhileFinishing() async throws {
        let (session, recorder, client, container, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: root); withExtendedLifetime(container) {} }
        await session.start()
        let original = try XCTUnwrap(session.activeNote)
        let other = MeetingNote(title: "Retained", status: .failed, audioDirectoryPath: original.audioDirectoryPath)
        container.mainContext.insert(other)
        let stop = Task { await session.stop() }
        await recorder.finishGate.waitForArrival()
        await session.regenerateSummary(for: other)
        XCTAssertEqual(client.summaries, 0)
        other.status = .failed
        await session.retry(for: other)
        XCTAssertEqual(client.transcriptions, 0)
        XCTAssertTrue(session.activeNote === original)
        recorder.finishGate.open()
        await stop.value
    }

    func testStopDuringPermissionWaitCancelsStartWithoutOpeningDevice() async throws {
        let permission = Gate()
        var permissionRequests = 0
        let (session, recorder, _, container, root) = try fixture {
            permissionRequests += 1
            if permissionRequests == 1 { await permission.wait() }
            return true
        }
        defer { try? FileManager.default.removeItem(at: root); withExtendedLifetime(container) {} }
        let start = Task { await session.start() }
        await permission.waitForArrival()
        await session.start()
        XCTAssertEqual(permissionRequests, 1)
        await session.stop()
        await session.start()
        XCTAssertEqual(permissionRequests, 1, "Keep ownership until the stale permission request completes")
        permission.open()
        await start.value
        XCTAssertEqual(recorder.starts, 0)
        XCTAssertNil(session.activeNote)
        XCTAssertFalse(session.isRecording)
        XCTAssertEqual(session.status, .done)
    }

    func testPartialStartFailureAwaitsRecorderTeardown() async throws {
        let (session, recorder, client, container, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: root); withExtendedLifetime(container) {} }
        recorder.startError = NSError(domain: "SyntheticEngineStart", code: 5)
        recorder.finishImmediately = true
        await session.start()
        XCTAssertEqual(recorder.finishes, 1, "Partial start still owns a writer that must close")
        XCTAssertEqual(session.status, .failed)
        XCTAssertEqual(session.activeNote?.status, .failed)
        XCTAssertNotNil(session.activeNote?.audioDirectoryPath)
        XCTAssertEqual(client.transcriptions, 0)
    }

    func testStaleErrorCallbackCannotStopANewerMeeting() async throws {
        let (session, recorder, _, container, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: root); withExtendedLifetime(container) {} }
        recorder.finishImmediately = true
        await session.start()
        let staleCallback = recorder.onError
        await session.stop()
        await session.start()
        let current = try XCTUnwrap(session.activeNote)
        await staleCallback?(NSError(domain: "OldTap", code: 5))
        XCTAssertTrue(session.isRecording)
        XCTAssertEqual(current.status, .recording)
        XCTAssertEqual(recorder.finishes, 1, "Old tap errors must not finalize the new writer")
    }

    func testRecorderErrorStopReleasesOwnershipOnlyAfterFinalization() async throws {
        let (session, recorder, client, container, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: root); withExtendedLifetime(container) {} }
        await session.start()
        let note = try XCTUnwrap(session.activeNote)
        let stop = Task { await recorder.onError?(NSError(domain: "SyntheticTap", code: 1)) }
        await recorder.finishGate.waitForArrival()
        await session.start()
        XCTAssertEqual(recorder.starts, 1)
        recorder.finishGate.open()
        await stop.value
        XCTAssertEqual(note.status, .failed)
        XCTAssertNotNil(note.audioDirectoryPath)
        XCTAssertEqual(client.transcriptions, 0)
        await session.start()
        XCTAssertEqual(recorder.starts, 2, "The failure must release the old busy operation")
    }

    func testStartCannotReplaceSessionWhileWAVFinishIsSuspended() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/test-fixtures/" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try ModelContainer(for: MeetingNote.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let recorder = FakeRecorder()
        let client = FakeClient()
        let session = IOSMeetingSession(modelContext: container.mainContext, client: client,
            recorder: recorder, rootDirectory: root, requestPermission: { true })
        await session.start()
        let original = try XCTUnwrap(session.activeNote)
        let stop = Task { await session.stop() }
        await recorder.finishGate.waitForArrival()
        XCTAssertEqual(client.transcriptions, 0, "No transcription before WAV finalization")
        XCTAssertEqual(session.status, .transcribing, "Finishing must publish a busy state, not recording")
        XCTAssertEqual(original.status, .transcribing)
        await session.start()
        XCTAssertEqual(recorder.starts, 1, "start must be refused while the old writer finalizes")
        XCTAssertTrue(session.activeNote === original, "the old operation must retain ownership")
        recorder.finishGate.open()
        await stop.value
        XCTAssertEqual(original.status, .done)
    }
}
