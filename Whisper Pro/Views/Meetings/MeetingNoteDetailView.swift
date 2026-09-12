import SwiftUI
import SwiftData

/// One meeting: an editable title, its metadata, the generated notes rendered as
/// markdown, and the full Me/Others transcript behind a collapsible section.
struct MeetingNoteDetailView: View {
    let note: MeetingNote
    let onBack: () -> Void
    let onDelete: (MeetingNote) -> Void

    @EnvironmentObject private var session: MeetingRecordingSession
    @Environment(\.modelContext) private var modelContext
    @ObservedObject private var theme = ThemeManager.shared

    @State private var titleDraft = ""
    @State private var utterances: [MeetingUtterance] = []
    @State private var isTranscriptExpanded = false
    @State private var showDeleteConfirmation = false
    @State private var didCopySummary = false
    // regenerateSummary() doesn't move the session's own status, so the progress
    // for that one action is tracked here.
    @State private var isRegenerating = false
    @FocusState private var isTitleFocused: Bool

    /// While the session is working on this note it holds the newer truth; the
    /// stored status only catches up on each save.
    private var status: MeetingStatus {
        session.activeNote?.id == note.id ? session.status : note.status
    }

    /// Regenerate/retry both drive the single shared session, so they stay out of
    /// reach while it is busy with a recording or another note.
    private var isSessionBusy: Bool {
        session.isRecording || session.status.isInProgress || isRegenerating
    }

    private var summaryMarkdown: String {
        (note.summaryMarkdown ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Divider()
                .overlay(AppTheme.Border.card.opacity(0.6))

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    metadata
                    statusNotice
                    summarySection
                    transcriptSection
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            titleDraft = note.title
            utterances = MeetingTranscript.utterances(from: note.segmentsJSON)
        }
        .onChange(of: note.segmentsJSON) { _, newValue in
            utterances = MeetingTranscript.utterances(from: newValue)
        }
        .onChange(of: isTitleFocused) { _, focused in
            if !focused { commitTitle() }
        }
        .onDisappear { commitTitle() }
        .confirmationDialog(
            "Delete Meeting?",
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                onDelete(note)
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(String(format: String(localized: "Are you sure you want to delete '%@'? This action cannot be undone."), MeetingFormat.title(for: note)))
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            Button {
                commitTitle()
                onBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(AppTheme.Text.secondary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(AppTheme.Surface.card))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Back to meetings")
            .accessibilityLabel(String(localized: "Back to meetings"))

            TextField("Meeting title", text: $titleDraft)
                .textFieldStyle(.plain)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(theme.resolvedPrimaryText)
                .lineLimit(1)
                .focused($isTitleFocused)
                .onSubmit {
                    commitTitle()
                    isTitleFocused = false
                }
                .frame(maxWidth: .infinity, alignment: .leading)

            actions
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if status == .failed {
                MeetingIconButton(
                    systemImage: "arrow.clockwise",
                    help: String(localized: "Retry transcription and notes"),
                    tint: AppTheme.Status.warningStrong
                ) {
                    Task { await session.retry(for: note) }
                }
                .disabled(isSessionBusy || note.audioDirectoryPath == nil)
            }

            if isRegenerating {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 30, height: 30)
            } else {
                MeetingIconButton(
                    systemImage: "sparkles",
                    help: String(localized: "Regenerate notes from the saved transcript")
                ) {
                    regenerate()
                }
                .disabled(isSessionBusy || utterances.isEmpty)
            }

            MeetingIconButton(
                systemImage: didCopySummary ? "checkmark" : "doc.on.doc",
                help: String(localized: "Copy notes to clipboard"),
                tint: didCopySummary ? AppTheme.Status.success : AppTheme.Selection.foreground
            ) {
                copySummary()
            }
            .disabled(summaryMarkdown.isEmpty)

            MeetingIconButton(
                systemImage: "trash",
                help: String(localized: "Delete this meeting"),
                tint: AppTheme.Status.error
            ) {
                showDeleteConfirmation = true
            }
        }
    }

    // MARK: - Metadata

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                metaChip(systemImage: "calendar", text: dateText)

                if note.duration > 0 {
                    metaChip(systemImage: "clock", text: MeetingFormat.duration(note.duration))
                }

                if let appName = note.appName, !appName.isEmpty {
                    metaChip(systemImage: "macwindow", text: appName)
                }

                if status != .done {
                    MeetingStatusBadge(status: status)
                }

                Spacer(minLength: 0)
            }

            if !modelSummary.isEmpty {
                Text(modelSummary)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(AppTheme.Text.muted)
                    .lineLimit(1)
            }
        }
    }

    private func metaChip(systemImage: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundColor(AppTheme.Text.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(AppTheme.Surface.card))
    }

    private var dateText: String {
        note.createdAt.formatted(
            .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()
        )
    }

    private var modelSummary: String {
        var parts: [String] = []
        if let model = note.transcriptionModelName, !model.isEmpty {
            parts.append(String(format: String(localized: "Transcribed with %@"), model))
        }
        if let model = note.aiModelName, !model.isEmpty {
            parts.append(String(format: String(localized: "Notes by %@"), model))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Status

    @ViewBuilder
    private var statusNotice: some View {
        if isRegenerating {
            MeetingInlineNotice(
                text: String(localized: "Writing new notes from the saved transcript…"),
                systemImage: "sparkles",
                tint: AppTheme.Status.infoStrong
            )
        } else {
            storedStatusNotice
        }
    }

    @ViewBuilder
    private var storedStatusNotice: some View {
        switch status {
        case .recording:
            MeetingInlineNotice(
                text: String(localized: "This meeting is being recorded right now."),
                systemImage: "record.circle",
                tint: AppTheme.Status.error
            )
        case .transcribing, .summarizing:
            MeetingInlineNotice(
                text: String(localized: "Working on this meeting — the notes appear as soon as it's done."),
                systemImage: "waveform",
                tint: AppTheme.Status.infoStrong
            )
        case .failed:
            MeetingInlineNotice(
                text: failureText,
                systemImage: "exclamationmark.triangle.fill",
                tint: AppTheme.Status.error
            )
        case .done:
            EmptyView()
        }
    }

    private var failureText: String {
        if session.activeNote?.id == note.id, let message = session.errorMessage, !message.isEmpty {
            return message
        }
        if note.audioDirectoryPath != nil {
            return String(localized: "This meeting couldn't be processed. Its audio was kept, so you can retry.")
        }
        return String(localized: "This meeting couldn't be processed and its audio is no longer available.")
    }

    // MARK: - Notes

    @ViewBuilder
    private var summarySection: some View {
        if !summaryMarkdown.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("Notes")

                MarkdownContentView(
                    summaryMarkdown,
                    fontSize: 13.5,
                    foregroundColor: AppTheme.Text.primary
                )
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppCardBackground(cornerRadius: 20))
        } else if status == .done {
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle("Notes")
                Text("No notes were generated for this meeting. Regenerate them from the transcript.")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(theme.resolvedSecondaryText)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppCardBackground(cornerRadius: 20))
        }
    }

    // MARK: - Transcript

    @ViewBuilder
    private var transcriptSection: some View {
        if !utterances.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                transcriptHeader

                if isTranscriptExpanded {
                    VStack(alignment: .leading, spacing: 11) {
                        ForEach(transcriptLines) { line in
                            transcriptRow(line)
                        }
                    }
                    .padding(.top, 14)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppCardBackground(cornerRadius: 20))
        }
    }

    private var transcriptHeader: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isTranscriptExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(AppTheme.Text.secondary)
                        .rotationEffect(.degrees(isTranscriptExpanded ? 90 : 0))

                    sectionTitle("Transcript")

                    Text("\(utterances.count)")
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundColor(AppTheme.Text.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(AppTheme.Surface.card))

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Transcript"))
            .accessibilityAddTraits(isTranscriptExpanded ? .isSelected : [])

            if isTranscriptExpanded {
                CopyIconButton(textToCopy: MeetingTranscript.plainText(utterances))
            }
        }
    }

    private func transcriptRow(_ line: MeetingTranscriptLine) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(MeetingFormat.timestamp(line.utterance.start))
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundColor(AppTheme.Text.muted)
                .lineLimit(1)
                // Wide enough for "[1:04:07]" at 11pt monospaced digits (~60pt).
                .frame(width: 64, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                if line.showsSpeaker {
                    Text(line.utterance.speaker.label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(line.utterance.speaker.tint)
                }

                Text(line.utterance.text)
                    .font(.system(size: 13))
                    .foregroundColor(AppTheme.Text.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Consecutive lines from the same speaker read as one turn, so the label is
    /// only repeated when the speaker actually changes.
    private var transcriptLines: [MeetingTranscriptLine] {
        var lines: [MeetingTranscriptLine] = []
        var previousSpeaker: MeetingSpeaker?
        for (index, utterance) in utterances.enumerated() {
            lines.append(
                MeetingTranscriptLine(
                    id: index,
                    utterance: utterance,
                    showsSpeaker: utterance.speaker != previousSpeaker
                )
            )
            previousSpeaker = utterance.speaker
        }
        return lines
    }

    // MARK: - Helpers

    private func sectionTitle(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(theme.resolvedPrimaryText)
    }

    private func commitTitle() {
        // onDisappear also fires on the way out of a delete, by which point reading
        // the model back is no longer safe.
        guard !note.isDeleted, note.modelContext != nil else { return }

        let trimmed = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        // A meeting always keeps a title; clearing the field just reverts it.
        guard !trimmed.isEmpty else {
            titleDraft = note.title
            return
        }
        guard trimmed != note.title else { return }
        note.title = trimmed
        try? modelContext.save()
    }

    private func regenerate() {
        guard !isRegenerating else { return }
        isRegenerating = true
        Task { @MainActor in
            await session.regenerateSummary(for: note)
            isRegenerating = false
        }
    }

    private func copySummary() {
        guard !summaryMarkdown.isEmpty else { return }
        _ = ClipboardManager.copyToClipboard(summaryMarkdown)
        withAnimation { didCopySummary = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withAnimation { didCopySummary = false }
        }
    }
}

private struct MeetingTranscriptLine: Identifiable {
    let id: Int
    let utterance: MeetingUtterance
    let showsSpeaker: Bool
}
