import Testing
@testable import WhisperPro

/// Regression cover for RecordingModeStartPolicy: dictation and meeting
/// recording both own the Mac microphone, so a start request for either mode
/// must be REFUSED while the other mode is active (recording OR post-
/// processing) — never auto-stopped, never handed off. Stopping stays with the
/// active mode's own toggle; the policy only arbitrates STARTS.
struct RecordingModeStartPolicyTests {

    // MARK: - Meeting start

    @Test func meetingStartRefusedWhileDictationIsActive() {
        let decision = RecordingModeStartPolicy.decideStart(
            for: .meeting,
            isDictationActive: true,
            isMeetingActive: false
        )

        #expect(decision == .refusedOtherModeActive(.dictation))
    }

    @Test func meetingStartAllowedWhenDictationIdle() {
        let decision = RecordingModeStartPolicy.decideStart(
            for: .meeting,
            isDictationActive: false,
            isMeetingActive: false
        )

        #expect(decision == .allowed)
    }

    // MARK: - Dictation start

    @Test func dictationStartRefusedWhileMeetingIsRecording() {
        let decision = RecordingModeStartPolicy.decideStart(
            for: .dictation,
            isDictationActive: false,
            isMeetingActive: true
        )

        #expect(decision == .refusedOtherModeActive(.meeting))
    }

    @Test func dictationStartAllowedWhenMeetingIdle() {
        let decision = RecordingModeStartPolicy.decideStart(
            for: .dictation,
            isDictationActive: false,
            isMeetingActive: false
        )

        #expect(decision == .allowed)
    }

    // MARK: - Symmetry / invariants

    /// The refusal must never name the requesting mode itself: an active
    /// opposite mode blocks the requester, nothing else does.
    @Test func refusalAlwaysNamesTheOtherMode() {
        #expect(RecordingModeStartPolicy.decideStart(
            for: .meeting, isDictationActive: true, isMeetingActive: false
        ) == .refusedOtherModeActive(.dictation))
        #expect(RecordingModeStartPolicy.decideStart(
            for: .dictation, isDictationActive: false, isMeetingActive: true
        ) == .refusedOtherModeActive(.meeting))
    }

    /// With both modes idle every start is allowed — the gate adds no friction
    /// in the normal case.
    @Test func bothIdleAllowsEveryStart() {
        #expect(RecordingModeStartPolicy.decideStart(
            for: .dictation, isDictationActive: false, isMeetingActive: false
        ) == .allowed)
        #expect(RecordingModeStartPolicy.decideStart(
            for: .meeting, isDictationActive: false, isMeetingActive: false
        ) == .allowed)
    }

    /// A mode being active itself does NOT block its own start decision at the
    /// policy level: each mode's existing self-guards (meeting !isRecording,
    /// dictation panel/state machine) own same-mode behavior, including stop.
    /// The policy refuses only on OPPOSITE-mode activity.
    @Test func ownActiveStateDoesNotRefuseAtPolicyLevel() {
        #expect(RecordingModeStartPolicy.decideStart(
            for: .dictation, isDictationActive: true, isMeetingActive: false
        ) == .allowed)
        #expect(RecordingModeStartPolicy.decideStart(
            for: .meeting, isDictationActive: false, isMeetingActive: true
        ) == .allowed)
    }
}
