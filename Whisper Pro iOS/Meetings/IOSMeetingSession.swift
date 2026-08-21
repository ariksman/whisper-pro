import AVFoundation
import Combine
import Foundation
import SwiftData

@MainActor
final class IOSMeetingSession: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var elapsedTime: TimeInterval = 0
    @Published private(set) var status: MeetingStatus = .done
    @Published private(set) var errorMessage: String?
    @Published private(set) var activeNote: MeetingNote?

    private let modelContext: ModelContext
    private let client: GroqMeetingClient
    private let recorder = IOSMeetingRecorder()
    private var audioDirectory: URL?
    private var startedAt: Date?
    private var elapsedTimer: Timer?

    init(modelContext: ModelContext, client: GroqMeetingClient = GroqMeetingClient()) {
        self.modelContext = modelContext
        self.client = client
        recorder.onError = { [weak self] error in
            Task { @MainActor in await self?.stopAfterRecorderFailure(error) }
        }
    }

    func toggle() async {
        if isRecording { await stop() } else { await start() }
    }

    func start() async {
        // Also reject during post-processing of the previous meeting, so the published
        // status of the in-flight transcription can't interleave with a new recording.
        guard !isRecording, status != .transcribing, status != .summarizing else { return }
        resetRuntimeState()
        guard await IOSMeetingRecorder.requestPermission() else {
            fail(IOSMeetingSessionError.microphonePermissionDenied)
            return
        }

        let id = UUID()
        let directory = Self.meetingsRootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        let note = MeetingNote(
            id: id,
            title: Self.defaultTitle(at: Date()),
            status: .recording,
            audioDirectoryPath: directory.path,
            transcriptionModelName: client.transcriptionModel,
            aiModelName: client.summaryModel
        )
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            modelContext.insert(note)
            try modelContext.save()
            activeNote = note
            audioDirectory = directory
            startedAt = Date()
            try recorder.start(in: directory)
            status = .recording
            isRecording = true
            startElapsedTimer()
        } catch {
            note.status = .failed
            try? modelContext.save()
            fail(error)
        }
    }

    func stop() async {
        guard isRecording, let note = activeNote, let directory = audioDirectory else { return }
        finishRecordingState()
        note.duration = Date().timeIntervalSince(startedAt ?? Date())
        // The recorder finalizes WAV segment headers asynchronously; awaiting it
        // guarantees transcription below never reads an unclosed mic-*.wav.
        await recorder.finishRecording()
        await process(note: note, directory: directory)
    }

    func retry(for note: MeetingNote) async {
        guard !isRecording, note.status == .failed, let path = note.audioDirectoryPath else { return }
        resetRuntimeState()
        activeNote = note
        audioDirectory = URL(fileURLWithPath: path, isDirectory: true)
        await process(note: note, directory: audioDirectory!)
    }

    func regenerateSummary(for note: MeetingNote) async {
        guard !isRecording else { return }
        do {
            let utterances = try Self.decodeTranscript(note.segmentsJSON)
            status = .summarizing
            note.status = .summarizing
            try modelContext.save()
            note.summaryMarkdown = try await client.generateSummary(transcript: utterances, title: note.title)
            note.aiModelName = client.summaryModel
            note.status = .done
            status = .done
            try modelContext.save()
        } catch {
            note.status = .failed
            try? modelContext.save()
            fail(error)
        }
    }

    private func process(note: MeetingNote, directory: URL) async {
        status = .transcribing
        note.status = .transcribing
        try? modelContext.save()
        do {
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("mic-") && $0.pathExtension == "wav" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard !files.isEmpty else { throw IOSMeetingSessionError.noRetainedAudio }
            var utterances: [MeetingUtterance] = []
            for (index, file) in files.enumerated() {
                let duration = try Self.audioDuration(at: file)
                let offset = TimeInterval(index) * 10 * 60
                let segments = try await client.transcribe(audioURL: file)
                utterances.append(contentsOf: segments.compactMap { segment in
                    let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return nil }
                    return MeetingUtterance(
                        speaker: .me,
                        start: offset + segment.start,
                        end: offset + (segment.end > segment.start ? segment.end : duration),
                        text: text
                    )
                })
            }
            let merged = Self.merge(utterances)
            note.segmentsJSON = String(data: try JSONEncoder().encode(merged), encoding: .utf8) ?? "[]"
            note.transcriptionModelName = client.transcriptionModel
            status = .summarizing
            note.status = .summarizing
            try modelContext.save()
            note.summaryMarkdown = try await client.generateSummary(transcript: merged, title: note.title)
            note.aiModelName = client.summaryModel
            note.status = .done
            note.audioDirectoryPath = nil
            try modelContext.save()
            try FileManager.default.removeItem(at: directory)
            status = .done
        } catch {
            note.status = .failed
            note.audioDirectoryPath = directory.path
            try? modelContext.save()
            fail(error)
        }
    }

    private static func merge(_ utterances: [MeetingUtterance]) -> [MeetingUtterance] {
        let sorted = utterances.sorted { $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start }
        var result: [MeetingUtterance] = []
        for utterance in sorted {
            if var previous = result.last,
               previous.speaker == utterance.speaker,
               utterance.start - previous.end < 1 {
                previous.end = max(previous.end, utterance.end)
                previous.text += " " + utterance.text
                result[result.count - 1] = previous
            } else {
                result.append(utterance)
            }
        }
        return result
    }

    private func startElapsedTimer() {
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let startedAt = self.startedAt else { return }
                self.elapsedTime = Date().timeIntervalSince(startedAt)
            }
        }
    }

    private func finishRecordingState() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        // Recorder teardown/finalization happens via the awaited
        // finishRecording() at each call site — NOT here, so the normal stop
        // path can suspend until the WAV headers are closed.
        isRecording = false
    }

    private func stopAfterRecorderFailure(_ error: Error) async {
        guard isRecording, let note = activeNote else { return }
        finishRecordingState()
        note.status = .failed
        note.duration = Date().timeIntervalSince(startedAt ?? Date())
        try? modelContext.save()
        await recorder.finishRecording()
        fail(error)
    }

    private func resetRuntimeState() {
        errorMessage = nil
        elapsedTime = 0
        status = .done
        activeNote = nil
        audioDirectory = nil
        startedAt = nil
    }

    private func fail(_ error: Error) {
        isRecording = false
        status = .failed
        errorMessage = error.localizedDescription
    }

    private static func decodeTranscript(_ json: String) throws -> [MeetingUtterance] {
        guard let data = json.data(using: .utf8) else { throw IOSMeetingSessionError.invalidTranscript }
        return try JSONDecoder().decode([MeetingUtterance].self, from: data)
    }

    private static func audioDuration(at url: URL) throws -> TimeInterval {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.processingFormat.sampleRate
    }

    private static func defaultTitle(at date: Date) -> String {
        "Meeting \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    private static var meetingsRootDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Meetings", isDirectory: true)
    }
}

enum IOSMeetingSessionError: LocalizedError {
    case microphonePermissionDenied
    case noRetainedAudio
    case invalidTranscript

    var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "Microphone access is off. Enable it in Settings."
        case .noRetainedAudio:
            return "No retained meeting audio was found to retry."
        case .invalidTranscript:
            return "The saved meeting transcript is invalid."
        }
    }
}
