import SwiftUI
import SwiftData
import AppKit

/// Meeting Notes: record a meeting (mic + system audio), then browse the notes the
/// session generated from it.
///
/// Master/detail is a drill-in rather than two panes: the detail canvas is ~710pt
/// wide, so splitting it would leave the markdown notes in a column too narrow to
/// read comfortably. Picking a meeting slides its detail in over the list.
struct MeetingsView: View {
    @EnvironmentObject private var session: MeetingRecordingSession
    @Environment(\.modelContext) private var modelContext
    @ObservedObject private var theme = ThemeManager.shared

    // A live @Query, so notes inserted by the session (it writes to the same main
    // context) appear and update in place — the dashboard's sentinel indicator is
    // only needed there because it loads its rows with a manual fetch.
    @Query(sort: \MeetingNote.createdAt, order: .reverse) private var notes: [MeetingNote]

    @State private var selectedNoteID: UUID?

    private var selectedNote: MeetingNote? {
        guard let selectedNoteID else { return nil }
        return notes.first { $0.id == selectedNoteID }
    }

    var body: some View {
        ZStack {
            if let note = selectedNote {
                MeetingNoteDetailView(
                    note: note,
                    onBack: { selectedNoteID = nil },
                    onDelete: delete
                )
                .id(note.id)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                listScreen
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: selectedNoteID)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - List

    private var listScreen: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                notices

                if notes.isEmpty {
                    emptyState
                } else {
                    meetingList
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 28)
            .padding(.horizontal, 24)
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Meetings")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundColor(theme.resolvedPrimaryText)
                Text("Record a meeting, then get a summary with decisions and action items.")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(theme.resolvedSecondaryText)
            }

            Spacer(minLength: 16)

            MeetingRecordControl()
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The mic-only fallback warning while recording, and any failure the session
    /// reported. Both are advisory — the meeting itself keeps its own status.
    @ViewBuilder
    private var notices: some View {
        if session.isRecording, let warning = session.warningMessage {
            MeetingInlineNotice(
                text: warning,
                systemImage: "exclamationmark.triangle.fill",
                tint: AppTheme.Status.warningStrong
            )
        }

        if let error = session.errorMessage {
            MeetingInlineNotice(
                text: error,
                systemImage: "xmark.octagon.fill",
                tint: AppTheme.Status.error
            )
        }
    }

    private var meetingList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(notes) { note in
                MeetingListRow(
                    note: note,
                    status: liveStatus(for: note),
                    action: { selectedNoteID = note.id }
                )

                if note.id != notes.last?.id {
                    Divider()
                        .overlay(theme.resolvedSecondaryText.opacity(0.10))
                        .padding(.horizontal, 6)
                }
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppCardBackground(cornerRadius: 28))
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "person.2.wave.2")
                .font(.system(size: 26, weight: .regular))
                .foregroundColor(theme.resolvedSecondaryText.opacity(0.5))
            Text("No meetings yet")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(theme.resolvedPrimaryText)
            Text("Start a recording before your call — Whisper Pro captures your microphone and the other side, then writes the notes.")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(theme.resolvedSecondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
        .background(AppCardBackground(cornerRadius: 28))
    }

    // MARK: - Actions

    /// While the session is working on a note it holds the newer truth; the stored
    /// status only catches up on each save.
    private func liveStatus(for note: MeetingNote) -> MeetingStatus {
        session.activeNote?.id == note.id ? session.status : note.status
    }

    private func delete(_ note: MeetingNote) {
        // Drop the detail without its exit transition: an animated removal would
        // keep the view around while the model behind it is already destroyed.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if selectedNoteID == note.id {
                selectedNoteID = nil
            }
        }

        modelContext.delete(note)
        try? modelContext.save()
    }
}

// MARK: - Record control

/// Header affordance: "Record meeting" when idle, a live timer with a Stop button
/// while recording, and a quiet progress pill while the notes are being produced.
private struct MeetingRecordControl: View {
    @EnvironmentObject private var session: MeetingRecordingSession

    var body: some View {
        if session.isRecording {
            recordingPill
        } else if session.status.isInProgress {
            processingPill
        } else {
            startButton
        }
    }

    private var startButton: some View {
        Button {
            Task { await session.start() }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "record.circle")
                    .font(.system(size: 13, weight: .semibold))
                Text("Record meeting")
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundColor(AppTheme.Text.onAccent)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(Capsule().fill(AppTheme.Accent.primary))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Start recording a meeting")
        .onHover { hovering in
            if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
    }

    private var recordingPill: some View {
        HStack(spacing: 10) {
            MeetingPulseDot()

            Text(MeetingFormat.duration(session.elapsedTime))
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(AppTheme.Text.primary)

            Rectangle()
                .fill(AppTheme.Status.error.opacity(0.22))
                .frame(width: 1, height: 16)

            Button {
                Task { await session.stop() }
            } label: {
                Text("Stop")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(AppTheme.Status.error)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Stop recording and write the notes")
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Capsule().fill(AppTheme.Status.error.opacity(0.10)))
        .overlay(Capsule().strokeBorder(AppTheme.Status.error.opacity(0.25), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Recording meeting"))
    }

    private var processingPill: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(session.status.label)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(AppTheme.Text.secondary)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Capsule().fill(AppTheme.Surface.card))
    }
}

// MARK: - List row

private struct MeetingListRow: View {
    let note: MeetingNote
    let status: MeetingStatus
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(MeetingFormat.title(for: note))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(AppTheme.Text.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    HStack(spacing: 6) {
                        Text(note.createdAt, format: .relative(presentation: .named))

                        if note.duration > 0 {
                            separator
                            Text(MeetingFormat.duration(note.duration))
                                .monospacedDigit()
                        }

                        if let appName = note.appName, !appName.isEmpty {
                            separator
                            Text(appName)
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(AppTheme.Text.secondary)
                }

                Spacer(minLength: 8)

                if status != .done {
                    MeetingStatusBadge(status: status)
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(AppTheme.Text.secondary.opacity(isHovering ? 0.85 : 0.4))
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovering ? Color.primary.opacity(0.045) : Color.clear)
        )
        .onHover { hovering in
            isHovering = hovering
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MeetingFormat.title(for: note))
        .accessibilityValue(status.label)
        .accessibilityAddTraits(.isButton)
    }

    private var separator: some View {
        Text("•")
            .foregroundColor(AppTheme.Text.secondary.opacity(0.5))
    }
}
