import Foundation

/// Pure start-gating policy for the two Mac recording modes that both own the
/// microphone: dictation (engine recorder panel) and meeting recording.
///
/// Strict mutual exclusion: a START request for either mode is REFUSED while
/// the opposite mode is active (recording or post-processing). The policy
/// never stops or hands off the active mode — stopping stays with that mode's
/// own toggle (meeting stop button/shortcut, dictation stop shortcut), which
/// remains fully usable. Same-mode activity does NOT refuse here: each mode's
/// existing self-guards own same-mode behavior.
enum RecordingModeStartPolicy {
    enum Mode: Equatable {
        case dictation
        case meeting
    }

    enum StartDecision: Equatable {
        /// The requesting mode may proceed with its start.
        case allowed
        /// The OPPOSITE mode is active; refuse. The payload names which mode
        /// owns the microphone right now, so callers can surface it to the UI.
        indirect case refusedOtherModeActive(Mode)
    }

    static func decideStart(
        for requested: Mode,
        isDictationActive: Bool,
        isMeetingActive: Bool
    ) -> StartDecision {
        switch requested {
        case .dictation:
            return isMeetingActive ? .refusedOtherModeActive(.meeting) : .allowed
        case .meeting:
            return isDictationActive ? .refusedOtherModeActive(.dictation) : .allowed
        }
    }
}
