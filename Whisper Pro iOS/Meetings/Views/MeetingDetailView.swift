import SwiftData
import SwiftUI
import UIKit

/// One meeting: an editable title, its metadata, the generated notes rendered as
/// markdown, and the full transcript behind a collapsible section.
///
/// iOS records a single microphone track, so the transcript is plain timestamped
/// text — there are no Me/Others turns to label the way the Mac has.
struct MeetingDetailView: View {
    let note: MeetingNote

    @EnvironmentObject private var session: IOSMeetingSession
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var titleDraft = ""
    @State private var utterances: [MeetingUtterance] = []
    @State private var isTranscriptExpanded = false
    @State private var showDeleteConfirmation = false
    @State private var copyCount = 0
    @State private var didCopy = false
    @State private var copyLabel = ""
    // regenerateSummary() doesn't move the session's own status, so the progress
    // for that one action is tracked here.
    @State private var isRegenerating = false
    @FocusState private var isTitleFocused: Bool

    /// While the session is working on this note it holds the newer truth; the
    /// stored status only catches up on each save.
    private var status: MeetingStatus {
        session.activeNote?.id == note.id ? session.status : note.status
    }

    /// Regenerate and retry both drive the single shared session, so they stay out
    /// of reach while it is busy with a recording or another note.
    private var isSessionBusy: Bool {
        session.isRecording || session.status.isInProgress || isRegenerating
    }

    private var summaryMarkdown: String {
        (note.summaryMarkdown ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Prefer the notes; a meeting whose summary never landed can still be shared
    /// as its raw transcript.
    private var shareText: String? {
        if !summaryMarkdown.isEmpty { return summaryMarkdown }
        let transcript = MeetingTranscript.plainText(utterances)
        return transcript.isEmpty ? nil : transcript
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                titleField
                metadata
                statusNotice
                summarySection
                transcriptSection
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .overlay(alignment: .bottom) { copyToast }
        .sensoryFeedback(.success, trigger: copyCount)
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
            Button("Delete", role: .destructive) { deleteMeeting() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("The recording, its transcript and the notes are removed. This can't be undone.")
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if let shareText {
                ShareLink(item: shareText, subject: Text(MeetingFormat.title(for: note))) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel(Text("Share notes"))
            }
        }

        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    regenerate()
                } label: {
                    Label("Regenerate notes", systemImage: "sparkles")
                }
                .disabled(isSessionBusy || utterances.isEmpty)

                if status == .failed {
                    Button {
                        Task { await session.retry(for: note) }
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                    }
                    .disabled(isSessionBusy || note.audioDirectoryPath == nil)
                }

                Button {
                    copy(summaryMarkdown, label: String(localized: "Notes copied"))
                } label: {
                    Label("Copy notes", systemImage: "doc.on.doc")
                }
                .disabled(summaryMarkdown.isEmpty)

                Divider()

                Button(role: .destructive) {
                    showDeleteConfirmation = true
                } label: {
                    Label("Delete meeting", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel(Text("Meeting actions"))
        }
    }

    // MARK: - Title and metadata

    private var titleField: some View {
        TextField("Meeting title", text: $titleDraft)
            .textFieldStyle(.plain)
            .font(.title2.weight(.bold))
            .foregroundStyle(Color.primary)
            .focused($isTitleFocused)
            .submitLabel(.done)
            .onSubmit {
                commitTitle()
                isTitleFocused = false
            }
            .accessibilityLabel(Text("Meeting title"))
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Three chips only just fit the narrowest iPhone, so they drop to two
            // rows rather than clipping.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { chips }
                VStack(alignment: .leading, spacing: 6) { chips }
            }

            if !modelSummary.isEmpty {
                Text(modelSummary)
                    .font(.caption2)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var chips: some View {
        MeetingMetaChip(systemImage: "calendar", text: dateText)

        if note.duration > 0 {
            MeetingMetaChip(systemImage: "clock", text: MeetingFormat.duration(note.duration))
        }

        if status != .done {
            MeetingStatusBadge(status: status)
        }
    }

    private var dateText: String {
        note.createdAt.formatted(.dateTime.day().month(.abbreviated).hour().minute())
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
                tint: Color.blue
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
                tint: Color.red
            )

        case .transcribing, .summarizing:
            MeetingInlineNotice(
                text: String(localized: "Working on this meeting — the notes appear as soon as it's done."),
                systemImage: "waveform",
                tint: Color.blue
            )

        case .failed:
            MeetingInlineNotice(
                text: failureText,
                systemImage: "exclamationmark.triangle.fill",
                tint: Color.red
            ) {
                if note.audioDirectoryPath != nil {
                    Button {
                        Task { await session.retry(for: note) }
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .disabled(isSessionBusy)
                }
            }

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
                MarkdownTextView(summaryMarkdown)
            }
            .meetingCard()
        } else if status == .done {
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle("Notes")
                Text("No notes were generated for this meeting. Regenerate them from the transcript.")
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .meetingCard()
        }
    }

    // MARK: - Transcript

    @ViewBuilder
    private var transcriptSection: some View {
        if !utterances.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                transcriptHeader

                if isTranscriptExpanded {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(transcriptLines) { line in
                            transcriptRow(line)
                        }
                    }
                    .padding(.top, 10)
                }
            }
            .meetingCard()
        }
    }

    private var transcriptHeader: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isTranscriptExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.secondary)
                        .rotationEffect(.degrees(isTranscriptExpanded ? 90 : 0))

                    sectionTitle("Transcript")

                    Text(verbatim: "\(utterances.count)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color(uiColor: .tertiarySystemFill)))

                    Spacer(minLength: 0)
                }
                // Grows the row's tap target past the text's own line height.
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Transcript"))
            .accessibilityValue(Text(isTranscriptExpanded ? String(localized: "Expanded") : String(localized: "Collapsed")))
            .accessibilityHint(Text("Shows the full timestamped transcript"))

            if isTranscriptExpanded {
                Button {
                    copy(MeetingTranscript.plainText(utterances), label: String(localized: "Transcript copied"))
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        // Keeps the tap target at the 44pt minimum.
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Copy transcript"))
            }
        }
    }

    private func transcriptRow(_ line: MeetingTranscriptLine) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(MeetingFormat.timestamp(line.utterance.start))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
                // Wide enough for "[1:04:07]" at caption size.
                .frame(width: 62, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                if line.showsSpeaker {
                    Text(line.utterance.speaker.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(line.utterance.speaker.tint)
                }

                Text(line.utterance.text)
                    .font(.subheadline)
                    .foregroundStyle(Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Consecutive lines from the same speaker read as one turn, so a label is only
    /// repeated when the speaker actually changes — and only at all when the note
    /// has two sides (see MeetingTranscript.hasMultipleSpeakers).
    private var transcriptLines: [MeetingTranscriptLine] {
        let isLabelled = MeetingTranscript.hasMultipleSpeakers(utterances)
        var lines: [MeetingTranscriptLine] = []
        var previousSpeaker: MeetingSpeaker?
        for (index, utterance) in utterances.enumerated() {
            lines.append(
                MeetingTranscriptLine(
                    id: index,
                    utterance: utterance,
                    showsSpeaker: isLabelled && utterance.speaker != previousSpeaker
                )
            )
            previousSpeaker = utterance.speaker
        }
        return lines
    }

    // MARK: - Copy toast

    @ViewBuilder
    private var copyToast: some View {
        if didCopy {
            Text(copyLabel)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Capsule().fill(.regularMaterial))
                .padding(.bottom, 24)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .accessibilityHidden(true)
        }
    }

    // MARK: - Actions

    /// Card chrome, styled like a grouped-list section header so it stays out of
    /// the way of the markdown headings the notes bring with them.
    private func sectionTitle(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(Color.secondary)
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

    private func copy(_ text: String, label: String) {
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        copyLabel = label
        copyCount += 1
        withAnimation(.easeOut(duration: 0.2)) { didCopy = true }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(.easeIn(duration: 0.25)) { didCopy = false }
        }
    }

    private func deleteMeeting() {
        // Leave the screen first: the pop is what releases the last strong reference
        // the detail holds on the model.
        isTitleFocused = false
        dismiss()
        modelContext.delete(note)
        try? modelContext.save()
    }
}

private struct MeetingTranscriptLine: Identifiable {
    let id: Int
    let utterance: MeetingUtterance
    let showsSpeaker: Bool
}
