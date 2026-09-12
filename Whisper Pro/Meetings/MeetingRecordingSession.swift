import Foundation
import Combine
import AppKit
import ApplicationServices
import SwiftData
import CoreAudio
import AVFoundation
import os

@MainActor
final class MeetingRecordingSession: ObservableObject {
    // Receipt: the product spec fixes 10-minute chunks; 16 kHz mono Int16 is about
    // 19.2 MB plus the WAV header, comfortably below the provider's 25 MB upload cap.
    static let segmentDuration: TimeInterval = 10 * 60

    @Published private(set) var isRecording = false
    @Published private(set) var elapsedTime: TimeInterval = 0
    @Published private(set) var status: MeetingStatus = .done
    @Published private(set) var errorMessage: String?
    @Published private(set) var warningMessage: String?
    @Published private(set) var activeNote: MeetingNote?

    private let modelContext: ModelContext
    private let modelManager: TranscriptionModelManager
    private let transcriber: MeetingTranscriber
    private let summaryService: MeetingSummaryService
    private let micRecorder = CoreAudioRecorder()
    private let logger = Logger(subsystem: "com.prakashjoshipax.whisperpro", category: "MeetingRecordingSession")

    /// Mic arbitration hook (see RecordingModeStartPolicy): reports whether the
    /// dictation recorder owns the microphone right now (starting/recording/
    /// processing). Injected after init by the composition root; nil means
    /// dictation is assumed idle.
    var dictationActivityProvider: (@MainActor () -> Bool)?

    private var systemRecorder: Any?
    private var isSystemAudioActive = false
    private var audioDirectory: URL?
    private var startedAt: Date?
    private var currentSegmentIndex = 0
    private var segmentStartedAt: Date?
    private var segmentTimer: Timer?
    private var elapsedTimer: Timer?
    private var transcriptionTasks: [Task<[MeetingUtterance], Error>] = []

    init(
        modelContext: ModelContext,
        modelManager: TranscriptionModelManager,
        serviceRegistry: TranscriptionServiceRegistry,
        aiService: AIService
    ) {
        self.modelContext = modelContext
        self.modelManager = modelManager
        self.transcriber = MeetingTranscriber(modelManager: modelManager, serviceRegistry: serviceRegistry)
        self.summaryService = MeetingSummaryService(aiService: aiService)
    }

    /// True while this session holds the microphone for a meeting — recording,
    /// or post-processing after a stop (the audio files are still being
    /// transcribed). Dictation start-gating consults this.
    var isMeetingBusyForStartGate: Bool {
        isRecording || status == .transcribing || status == .summarizing
    }

    func toggle() async {
        if isRecording { await stop() } else { await start() }
    }

    func start() async {
        // Busy states cover the window where stop() has cleared isRecording but is
        // still transcribing/summarizing — starting then would let the old stop()
        // delete the new meeting's audio directory.
        guard !isRecording, status != .transcribing, status != .summarizing else { return }
        // Strict mic mutual exclusion (see RecordingModeStartPolicy): while
        // dictation is active, refuse — never auto-stop it; its own stop
        // shortcut stays usable.
        let dictationBusy = dictationActivityProvider?() ?? false
        if case .refusedOtherModeActive = RecordingModeStartPolicy.decideStart(
            for: .meeting,
            isDictationActive: dictationBusy,
            isMeetingActive: isRecording
        ) {
            errorMessage = String(localized: "Stop dictation before starting a meeting recording")
            logger.notice("Meeting start refused: dictation is active")
            return
        }
        resetRuntimeState()

        let context = Self.captureWindowContext()
        let id = UUID()
        let directory = Self.meetingsRootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            fail(error)
            return
        }

        let note = MeetingNote(
            id: id,
            title: context.windowTitle ?? context.appName ?? String(localized: "Meeting"),
            appName: context.appName,
            appBundleId: context.bundleID,
            status: .recording,
            audioDirectoryPath: directory.path,
            transcriptionModelName: modelManager.currentTranscriptionModel?.name,
            aiModelName: summaryService.currentModelName
        )
        modelContext.insert(note)
        do {
            try modelContext.save()
        } catch {
            try? FileManager.default.removeItem(at: directory)
            fail(error)
            return
        }

        activeNote = note
        audioDirectory = directory
        startedAt = Date()
        segmentStartedAt = startedAt

        do {
            let deviceID = AudioDeviceManager.shared.getCurrentDevice()
            try micRecorder.startRecording(toOutputFile: segmentURL(track: "mic", index: 0), deviceID: deviceID)
        } catch {
            note.status = .failed
            try? modelContext.save()
            fail(error)
            return
        }

        startSystemAudioIfAvailable(at: segmentURL(track: "sys", index: 0))
        status = .recording
        isRecording = true
        startTimers()
        logger.notice("Meeting recording started")
    }

    func stop() async {
        guard isRecording, let note = activeNote else { return }
        segmentTimer?.invalidate()
        elapsedTimer?.invalidate()
        segmentTimer = nil
        elapsedTimer = nil
        isRecording = false

        micRecorder.stopRecording()
        stopSystemAudio()
        enqueueSegment(index: currentSegmentIndex, duration: currentSegmentElapsed)
        status = .transcribing
        note.status = .transcribing
        note.duration = Date().timeIntervalSince(startedAt ?? Date())
        try? modelContext.save()

        do {
            var utterances: [MeetingUtterance] = []
            for task in transcriptionTasks {
                utterances.append(contentsOf: try await task.value)
            }
            transcriptionTasks.removeAll()
            let merged = MeetingTranscriber.merge(utterances)
            note.segmentsJSON = String(data: try JSONEncoder().encode(merged), encoding: .utf8) ?? "[]"
            note.transcriptionModelName = transcriber.currentModelName
            status = .summarizing
            note.status = .summarizing
            try modelContext.save()

            note.summaryMarkdown = try await summaryService.generateSummary(transcript: merged, title: note.title)
            note.aiModelName = summaryService.currentModelName
            note.status = .done
            note.audioDirectoryPath = nil
            try modelContext.save()

            if let audioDirectory { try FileManager.default.removeItem(at: audioDirectory) }
            status = .done
            NotificationCenter.default.post(name: .meetingNoteSaved, object: note)
            logger.notice("Meeting note saved")
        } catch {
            // Cancel any not-yet-awaited segment tasks so a failure doesn't leave them
            // running detached (their results would never be consumed).
            for task in transcriptionTasks where !task.isCancelled { task.cancel() }
            transcriptionTasks.removeAll()
            note.status = .failed
            note.audioDirectoryPath = audioDirectory?.path
            try? modelContext.save()
            fail(error)
        }
    }

    /// Re-runs summary generation from the stored transcript of a finished note.
    func regenerateSummary(for note: MeetingNote) async {
        guard !isRecording, status != .transcribing, status != .summarizing else { return }
        do {
            try await summaryService.regenerate(for: note)
            try modelContext.save()
            NotificationCenter.default.post(name: .meetingNoteSaved, object: note)
        } catch {
            try? modelContext.save()
            fail(error)
        }
    }

    /// Retries transcription and summarization for a failed note whose audio was retained.
    func retry(for note: MeetingNote) async {
        guard !isRecording,
              status != .transcribing, status != .summarizing,
              note.status == .failed,
              let directoryPath = note.audioDirectoryPath else { return }
        resetRuntimeState()
        activeNote = note
        audioDirectory = URL(fileURLWithPath: directoryPath, isDirectory: true)
        status = .transcribing
        note.status = .transcribing
        try? modelContext.save()

        do {
            let micFiles = try FileManager.default.contentsOfDirectory(
                at: audioDirectory!,
                includingPropertiesForKeys: nil
            ).filter { $0.lastPathComponent.hasPrefix("mic-") && $0.pathExtension == "wav" }
             .sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard !micFiles.isEmpty else { throw MeetingRecordingError.noRetainedAudio }

            var utterances: [MeetingUtterance] = []
            for (index, micURL) in micFiles.enumerated() {
                let duration = try Self.audioDuration(at: micURL)
                let micUtterances = try await transcriber.transcribe(
                    audioURL: micURL,
                    speaker: .me,
                    segmentIndex: index,
                    segmentDuration: duration
                )
                utterances.append(contentsOf: micUtterances)
                let systemURL = segmentURL(track: "sys", index: index)
                if FileManager.default.fileExists(atPath: systemURL.path) {
                    let systemUtterances = try await transcriber.transcribe(
                        audioURL: systemURL,
                        speaker: .others,
                        segmentIndex: index,
                        segmentDuration: duration
                    )
                    utterances.append(contentsOf: systemUtterances)
                }
            }

            let merged = MeetingTranscriber.merge(utterances)
            note.segmentsJSON = String(data: try JSONEncoder().encode(merged), encoding: .utf8) ?? "[]"
            note.transcriptionModelName = transcriber.currentModelName
            status = .summarizing
            note.status = .summarizing
            try modelContext.save()
            note.summaryMarkdown = try await summaryService.generateSummary(transcript: merged, title: note.title)
            note.aiModelName = summaryService.currentModelName
            note.status = .done
            note.audioDirectoryPath = nil
            try modelContext.save()
            try FileManager.default.removeItem(at: audioDirectory!)
            status = .done
            NotificationCenter.default.post(name: .meetingNoteSaved, object: note)
        } catch {
            note.status = .failed
            note.audioDirectoryPath = directoryPath
            try? modelContext.save()
            fail(error)
        }
    }

    private func rotateSegment() {
        guard isRecording else { return }
        let finishedIndex = currentSegmentIndex
        let nextIndex = finishedIndex + 1
        do {
            try micRecorder.rotateOutputFile(to: segmentURL(track: "mic", index: nextIndex))
            if #available(macOS 14.4, *),
               let recorder = systemRecorder as? SystemAudioTapRecorder,
               isSystemAudioActive {
                try recorder.rotate(to: segmentURL(track: "sys", index: nextIndex))
            }
            currentSegmentIndex = nextIndex
            enqueueSegment(index: finishedIndex, duration: Self.segmentDuration)
            segmentStartedAt = Date()
        } catch {
            // The index only advances after BOTH tracks rotated, so on a partial
            // failure the finished segment is still `currentSegmentIndex` and the
            // stop() below enqueues it after stopping the recorders — the completed
            // audio is transcribed instead of silently dropped.
            Task { await stopAfterRotationFailure(error) }
        }
    }

    private func stopAfterRotationFailure(_ error: Error) async {
        errorMessage = error.localizedDescription
        await stop()
    }

    private func enqueueSegment(index: Int, duration: TimeInterval) {
        guard duration > 0 else { return }
        let micURL = segmentURL(track: "mic", index: index)
        transcriptionTasks.append(Task {
            try await transcriber.transcribe(
                audioURL: micURL,
                speaker: .me,
                segmentIndex: index,
                segmentDuration: duration
            )
        })
        if isSystemAudioActive {
            let systemURL = segmentURL(track: "sys", index: index)
            transcriptionTasks.append(Task {
                try await transcriber.transcribe(
                    audioURL: systemURL,
                    speaker: .others,
                    segmentIndex: index,
                    segmentDuration: duration
                )
            })
        }
    }

    private func startSystemAudioIfAvailable(at url: URL) {
        guard #available(macOS 14.4, *) else {
            warningMessage = String(localized: "System audio requires macOS 14.4 or later. This meeting will record microphone audio only.")
            return
        }
        let recorder = SystemAudioTapRecorder()
        do {
            try recorder.start(writingTo: url)
            systemRecorder = recorder
            isSystemAudioActive = true
        } catch {
            recorder.stop()
            warningMessage = String(localized: "System audio could not be captured. This meeting will record microphone audio only. Check Audio Capture permission in System Settings.")
            logger.warning("System audio unavailable: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func stopSystemAudio() {
        if #available(macOS 14.4, *), let recorder = systemRecorder as? SystemAudioTapRecorder {
            recorder.stop()
        }
        systemRecorder = nil
    }

    private func startTimers() {
        segmentTimer = Timer.scheduledTimer(withTimeInterval: Self.segmentDuration, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.rotateSegment() }
        }
        // UI elapsed time only; one-second cadence is the displayed precision, not a capacity limit.
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let startedAt = self.startedAt else { return }
                self.elapsedTime = Date().timeIntervalSince(startedAt)
            }
        }
    }

    private var currentSegmentElapsed: TimeInterval {
        Date().timeIntervalSince(segmentStartedAt ?? Date())
    }

    private func segmentURL(track: String, index: Int) -> URL {
        audioDirectory!.appendingPathComponent(String(format: "%@-%03d.wav", track, index))
    }

    private func resetRuntimeState() {
        errorMessage = nil
        warningMessage = nil
        elapsedTime = 0
        currentSegmentIndex = 0
        // Drop any stale task handles from a previous meeting before starting a new one.
        for task in transcriptionTasks where !task.isCancelled { task.cancel() }
        transcriptionTasks = []
        isSystemAudioActive = false
        systemRecorder = nil
    }

    private func fail(_ error: Error) {
        isRecording = false
        status = .failed
        errorMessage = error.localizedDescription
        logger.error("Meeting recording failed: \(error.localizedDescription, privacy: .public)")
    }

    private static var meetingsRootDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.prakashjoshipax.WhisperPro", isDirectory: true)
            .appendingPathComponent("Recordings", isDirectory: true)
            .appendingPathComponent("Meetings", isDirectory: true)
    }

    private static func captureWindowContext() -> (appName: String?, bundleID: String?, windowTitle: String?) {
        guard let app = NSWorkspace.shared.frontmostApplication else { return (nil, nil, nil) }
        let applicationElement = AXUIElementCreateApplication(app.processIdentifier)
        var focusedWindow: CFTypeRef?
        var title: CFTypeRef?
        if AXUIElementCopyAttributeValue(applicationElement, kAXFocusedWindowAttribute as CFString, &focusedWindow) == .success,
           let focusedWindow {
            AXUIElementCopyAttributeValue(focusedWindow as! AXUIElement, kAXTitleAttribute as CFString, &title)
        }
        let normalizedTitle = (title as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (app.localizedName, app.bundleIdentifier, normalizedTitle?.isEmpty == false ? normalizedTitle : nil)
    }

    private static func audioDuration(at url: URL) throws -> TimeInterval {
        let file = try AVAudioFile(forReading: url)
        return TimeInterval(file.length) / file.processingFormat.sampleRate
    }
}

enum MeetingRecordingError: LocalizedError {
    case noRetainedAudio

    var errorDescription: String? { "No retained meeting audio was found to retry." }
}
