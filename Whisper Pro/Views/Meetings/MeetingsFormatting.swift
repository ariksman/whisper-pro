import SwiftUI

/// Formatting helpers and the small shared chrome used by the Meetings list and
/// detail screens, kept in one place so both speak the same visual language.
enum MeetingFormat {
    /// Clock-style duration: "4:07" under an hour, "1:04:07" above it.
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

    /// Transcript timestamp, e.g. "[4:07]" or "[1:04:07]".
    static func timestamp(_ seconds: TimeInterval) -> String {
        "[" + duration(seconds) + "]"
    }

    /// Title shown for a note whose captured window title was empty.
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
        case .recording: return AppTheme.Status.error
        case .transcribing, .summarizing: return AppTheme.Status.infoStrong
        case .done: return AppTheme.Status.positive
        case .failed: return AppTheme.Status.error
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
        case .me: return AppTheme.Accent.primary
        case .others: return AppTheme.Data.transcript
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

    static func plainText(_ utterances: [MeetingUtterance]) -> String {
        utterances
            .map { "\(MeetingFormat.timestamp($0.start)) \($0.speaker.label): \($0.text)" }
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
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(status.tint)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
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
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.7)
                .frame(width: 9, height: 9)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(status.tint)
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(status.tint)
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
            .fill(AppTheme.Status.error)
            .frame(width: size, height: size)
            .opacity(isPulsing ? 0.35 : 1)
            .animation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true), value: isPulsing)
            .onAppear { isPulsing = true }
            .accessibilityHidden(true)
    }
}

/// Unobtrusive inline warning/error line used above the meetings list.
struct MeetingInlineNotice: View {
    let text: String
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(tint)
                .padding(.top, 1)

            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(AppTheme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tint.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(tint.opacity(0.18), lineWidth: 1)
                )
        )
    }
}

/// Square icon button used for the meeting detail's actions, matching the app's
/// other icon affordances (see CopyIconButton).
struct MeetingIconButton: View {
    let systemImage: String
    let help: String
    var tint: Color = AppTheme.Selection.foreground
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(isEnabled ? tint : AppTheme.Text.disabled)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isHovering && isEnabled ? AppTheme.Surface.controlActive : AppTheme.Surface.card)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(AppTheme.Border.subtle, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}
