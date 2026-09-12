import Foundation

/// All device/control ownership stays on the main actor, including asynchronous
/// finalization. There is no interval in which a stale finalizer may clean up a
/// newer recording. Multiple finish callers share the same result.
@MainActor
final class MeetingRecorderLifecycle {
    private enum State {
        case idle
        case recording(UUID)
        case finishing(Task<Void, Error>)
    }
    private var state: State = .idle

    var recordingID: UUID? {
        if case .recording(let id) = state { return id }
        return nil
    }
    var isRecording: Bool { recordingID != nil }

    func beginRecording() -> Bool {
        guard case .idle = state else { return false }
        state = .recording(UUID())
        return true
    }

    func beginFinishing(finalize: @escaping () async throws -> Void,
                        cleanup: @escaping () -> Void) -> Task<Void, Error>? {
        if case .finishing(let task) = state { return task }
        guard isRecording else { return nil }
        let task = Task<Void, Error> {
            defer { cleanup(); state = .idle }
            try await finalize()
        }
        state = .finishing(task)
        return task
    }
}
