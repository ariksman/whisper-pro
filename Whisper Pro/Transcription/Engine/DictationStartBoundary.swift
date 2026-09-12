import Foundation

/// The engine's start ownership seam. No devices, services, or app initialization.
@MainActor
final class DictationStartBoundary {
    private(set) var activeID: UUID?
    private var acquisitionID: UUID?
    var meetingIsBusy: (@MainActor () -> Bool)?
    var isBusy: Bool { activeID != nil || acquisitionID != nil }

    func reserve(isIdle: Bool) -> UUID? {
        guard isIdle, !isBusy,
              RecordingModeStartPolicy.decideStart(for: .dictation,
                isDictationActive: false, isMeetingActive: meetingIsBusy?() ?? false) == .allowed else { return nil }
        let id = UUID()
        activeID = id
        return id
    }

    func cancel() { activeID = nil }

    func release(_ id: UUID) {
        if activeID == id { activeID = nil }
    }

    func acquire(_ id: UUID, start: () async throws -> Void,
                 stopAbandoned: () async -> Void) async throws -> Bool {
        guard activeID == id, acquisitionID == nil,
              !(meetingIsBusy?() ?? false), !Task.isCancelled else { return false }
        acquisitionID = id
        defer { acquisitionID = nil }
        do {
            try await start()
        } catch {
            guard activeID == id, !Task.isCancelled else {
                await stopAbandoned()
                return false
            }
            throw error
        }
        guard activeID == id, !Task.isCancelled else {
            await stopAbandoned()
            return false
        }
        return true
    }
}
