import SwiftUI

/// Formatting helpers and the small shared chrome used by the Meetings list and
/// detail screens, kept in one place so both speak the same visual language.
///
/// Deliberately mirrors the macOS `MeetingsFormatting.swift` API, but paints with
/// system colors: AppTheme belongs to the macOS target only, and on iOS the
/// semantic colors are what keeps the screens right in light and dark mode.
enum MeetingFormat {
    /// Compact clock duration: "4:07" under an hour, "1:04:07" above it.
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded()), 0)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secondsPart = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secondsPart)
        }
        return String(format: "%d:%02d", minutes, secondsPart)
    }

    /// Zero-padded live timer: "00:05", "04:07", "1:04:07". Padding the minutes
    /// keeps the running timer from shifting width on its first ten seconds.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded()), 0)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secondsPart = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secondsPart)
        }
        return String(format: "%02d:%02d", minutes, secondsPart)
    }

    /// Transcript timestamp, e.g. "[4:07]" or "[1:04:07]".
    static func timestamp(_ seconds: TimeInterval) -> String {
        "[" + duration(seconds) + "]"
    }

    /// Title shown for a note whose title was cleared.
    static func title(for note: MeetingNote) -> String {
        let trimmed = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "Untitled meeting") : trimmed
    }
}

extension MeetingStatus {
    var label: String {
        switch self {
        case .recording: return String(localized: "Recording")
        case .transcribing: return String(localized: "Transcribing")
        case .summarizing: return String(localized: "Writing notes")
        case .done: return String(localized: "Ready")
        case .failed: return String(localized: "Failed")
        }
    }

    /// True while the session is still producing the note, i.e. actions that read
    /// the transcript have to wait.
    var isInProgress: Bool {
        self == .transcribing || self == .summarizing
    }

    var tint: Color {
        switch self {
        case .recording: return Color.red
        case .transcribing, .summarizing: return Color.blue
        case .done: return Color.green
        case .failed: return Color.red
        }
    }
}

extension MeetingSpeaker {
    var label: String {
        switch self {
        case .me: return String(localized: "Me")
        case .others: return String(localized: "Others")
        }
    }

    var tint: Color {
        switch self {
        case .me: return Color.accentColor
        case .others: return Color.teal
        }
    }
}

/// Reads the utterances a note stores as JSON. A note that is still recording (or
/// that failed before its transcript landed) simply has none yet.
enum MeetingTranscript {
    static func utterances(from json: String) -> [MeetingUtterance] {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([MeetingUtterance].self, from: data) else {
            return []
        }
        return decoded
    }

    /// iPhone records one microphone track, so its own notes are all `.me` and
    /// speaker labels would be noise. A note recorded on the Mac and synced over
    /// does carry both sides, and dropping its labels would lose the dialogue.
    static func hasMultipleSpeakers(_ utterances: [MeetingUtterance]) -> Bool {
        guard let first = utterances.first?.speaker else { return false }
        return utterances.contains { $0.speaker != first }
    }

    static func plainText(_ utterances: [MeetingUtterance]) -> String {
        let isLabelled = hasMultipleSpeakers(utterances)
        return utterances
            .map { utterance in
                let stamp = MeetingFormat.timestamp(utterance.start)
                return isLabelled
                    ? "\(stamp) \(utterance.speaker.label): \(utterance.text)"
                    : "\(stamp) \(utterance.text)"
            }
            .joined(separator: "\n")
    }
}

// MARK: - Shared chrome

/// Compact status pill for everything that isn't a plain finished note.
struct MeetingStatusBadge: View {
    let status: MeetingStatus

    var body: some View {
        HStack(spacing: 5) {
            leading
            Text(status.label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(status.tint)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(status.tint.opacity(0.12)))
        .overlay(Capsule().strokeBorder(status.tint.opacity(0.22), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status.label)
    }

    @ViewBuilder
    private var leading: some View {
        switch status {
        case .recording:
            MeetingPulseDot(size: 7)
        case .transcribing, .summarizing:
            // ProgressView ignores controlSize on iOS, so it is scaled by hand into
            // a fixed box that matches the pill's other glyphs.
            ProgressView()
                .scaleEffect(0.55)
                .frame(width: 11, height: 11)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(status.tint)
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(status.tint)
        }
    }
}

/// Breathing red dot for the live recording state. The animation only exists while
/// this view is on screen, so nothing keeps ticking once recording stops.
struct MeetingPulseDot: View {
    var size: CGFloat = 8

    @State private var isPulsing = false

    var body: some View {
        Circle()
            .fill(Color.red)
            .frame(width: size, height: size)
            .opacity(isPulsing ? 0.3 : 1)
            .animation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true), value: isPulsing)
            .onAppear { isPulsing = true }
            .accessibilityHidden(true)
    }
}

/// Unobtrusive inline warning/error card, optionally carrying its own recovery
/// action (Retry on a failed note, Open Setup when the API key is missing).
struct MeetingInlineNotice<Trailing: View>: View {
    let text: String
    let systemImage: String
    let tint: Color
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: systemImage)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)

                Text(text)
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            trailing()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(tint.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(tint.opacity(0.20), lineWidth: 1)
                )
        )
    }
}

extension MeetingInlineNotice where Trailing == EmptyView {
    init(text: String, systemImage: String, tint: Color) {
        self.init(text: text, systemImage: systemImage, tint: tint) { EmptyView() }
    }
}

/// Small icon + text chip used for a meeting's date and duration.
struct MeetingMetaChip: View {
    let systemImage: String
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.caption2.weight(.semibold))
            Text(text)
                .font(.caption)
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundStyle(Color.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color(uiColor: .tertiarySystemFill)))
        .accessibilityElement(children: .combine)
    }
}

/// Press feedback for the record controls. `.plain` gives none on iOS, and the
/// record button is the screen's primary action — it has to answer the finger.
struct MeetingPressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == MeetingPressableButtonStyle {
    static var meetingPressable: MeetingPressableButtonStyle { MeetingPressableButtonStyle() }
}

extension View {
    /// The grouped-list card the detail screen's sections sit on.
    func meetingCard(cornerRadius: CGFloat = 16) -> some View {
        self
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            )
    }
}
