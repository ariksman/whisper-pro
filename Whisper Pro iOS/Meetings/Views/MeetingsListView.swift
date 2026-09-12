import SwiftData
import SwiftUI

/// Meeting Notes on iPhone: the recorded meetings, and the one control that starts
/// and stops a recording.
///
/// The record control is pinned to the bottom safe area rather than the navigation
/// bar — it is the screen's primary action and belongs under the thumb, the way
/// Voice Memos does it.
struct MeetingsListView: View {
    /// Owned by RootTabView: the keychain isn't observable, so the answer is
    /// re-read on tab switches and on foreground rather than watched.
    let hasGroqKey: Bool
    let onOpenSetup: () -> Void

    @EnvironmentObject private var session: IOSMeetingSession
    @Environment(\.modelContext) private var modelContext

    // A live @Query, so notes the session inserts (it writes to the same main
    // context) appear and update in place while a meeting is being processed.
    @Query(sort: \MeetingNote.createdAt, order: .reverse) private var notes: [MeetingNote]

    // The session only clears its error on the next start/retry, so the card would
    // otherwise stay pinned over the list forever. Dismissing is local and only
    // hides that exact message — a new failure shows up again.
    @State private var dismissedError: String?

    var body: some View {
        NavigationStack {
            Group {
                if notes.isEmpty {
                    emptyState
                } else {
                    meetingList
                }
            }
            .navigationTitle("Meetings")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                recordBar
            }
        }
    }

    // MARK: - List

    private var meetingList: some View {
        List {
            ForEach(notes) { note in
                NavigationLink {
                    MeetingDetailView(note: note)
                } label: {
                    MeetingListRow(note: note, status: liveStatus(for: note))
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    // Deleting a note the session is still writing to would pull the
                    // model out from under it, so that one row keeps its content.
                    if !isBusy(with: note) {
                        Button(role: .destructive) {
                            delete(note)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No meetings yet", systemImage: "person.2.wave.2")
        } description: {
            Text("Record a conversation and Whisper Pro writes it up — an overview, the topics you covered, and the action items.")
        }
    }

    // MARK: - Record control

    /// Four states, one slot: missing key, idle, live, and processing. The error the
    /// session last reported sits above all of them.
    private var recordBar: some View {
        VStack(spacing: 10) {
            if let error = visibleError {
                MeetingInlineNotice(
                    text: error,
                    systemImage: "exclamationmark.triangle.fill",
                    tint: Color.red
                ) {
                    Button("Dismiss") { dismissedError = error }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                }
            }

            // A live or processing session outranks the key hint: the key can go
            // missing mid-meeting, and Stop has to stay reachable regardless.
            if session.isRecording {
                recordingCard
            } else if session.status.isInProgress {
                processingCard
            } else if !hasGroqKey {
                missingKeyCard
            } else {
                startButton
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .animation(.snappy(duration: 0.25), value: session.isRecording)
        .animation(.snappy(duration: 0.25), value: session.status)
        .animation(.snappy(duration: 0.25), value: visibleError)
        .sensoryFeedback(.impact(weight: .medium), trigger: session.isRecording)
    }

    private var missingKeyCard: some View {
        MeetingInlineNotice(
            text: String(localized: "Add a Groq API key to transcribe meetings and write the notes."),
            systemImage: "key.fill",
            tint: Color.orange
        ) {
            Button("Open Setup", action: onOpenSetup)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
        }
    }

    private var startButton: some View {
        Button {
            Task { await session.start() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "record.circle.fill")
                    .font(.title3)
                Text("Record meeting")
                    .font(.headline)
            }
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(Capsule().fill(Color.red))
            .contentShape(Capsule())
        }
        .buttonStyle(.meetingPressable)
        .accessibilityLabel(Text("Record meeting"))
        .accessibilityHint(Text("Starts recording your microphone"))
    }

    private var recordingCard: some View {
        HStack(spacing: 12) {
            MeetingPulseDot(size: 10)

            VStack(alignment: .leading, spacing: 1) {
                Text("Recording")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.red)
                Text(MeetingFormat.clock(session.elapsedTime))
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.primary)
            }

            Spacer(minLength: 8)

            Button {
                Task { await session.stop() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "stop.fill")
                        .font(.footnote)
                    Text("Stop")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 18)
                .frame(height: 44)
                .background(Capsule().fill(Color.red))
                .contentShape(Capsule())
            }
            .buttonStyle(.meetingPressable)
            .accessibilityLabel(Text("Stop recording"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.red.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.red.opacity(0.22), lineWidth: 1)
                )
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Recording, \(MeetingFormat.clock(session.elapsedTime))"))
    }

    private var processingCard: some View {
        HStack(spacing: 12) {
            ProgressView()

            VStack(alignment: .leading, spacing: 1) {
                Text(session.status.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                Text("Keep Whisper Pro open until the notes are ready.")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
        )
        .accessibilityElement(children: .combine)
    }

    // MARK: - Actions

    private var visibleError: String? {
        guard let error = session.errorMessage, !error.isEmpty, error != dismissedError else { return nil }
        return error
    }

    /// While the session is working on a note it holds the newer truth; the stored
    /// status only catches up on each save.
    private func liveStatus(for note: MeetingNote) -> MeetingStatus {
        session.activeNote?.id == note.id ? session.status : note.status
    }

    private func isBusy(with note: MeetingNote) -> Bool {
        guard session.activeNote?.id == note.id else { return false }
        return session.isRecording || session.status.isInProgress
    }

    private func delete(_ note: MeetingNote) {
        modelContext.delete(note)
        try? modelContext.save()
    }
}

// MARK: - Row

private struct MeetingListRow: View {
    let note: MeetingNote
    let status: MeetingStatus

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(MeetingFormat.title(for: note))
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 5) {
                    Text(note.createdAt, format: .relative(presentation: .named))

                    if note.duration > 0 {
                        Text(verbatim: "•")
                            .foregroundStyle(Color.secondary.opacity(0.5))
                        Text(MeetingFormat.duration(note.duration))
                            .monospacedDigit()
                    }
                }
                .font(.caption)
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            if status != .done {
                MeetingStatusBadge(status: status)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(MeetingFormat.title(for: note)))
        .accessibilityValue(Text(status.label))
    }
}
