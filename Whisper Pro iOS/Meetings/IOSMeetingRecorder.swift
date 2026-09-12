import AVFoundation
import Foundation

@MainActor
final class IOSMeetingRecorder: IOSMeetingRecording {
    enum RecorderError: LocalizedError {
        case invalidInputFormat(sampleRate: Double, channels: AVAudioChannelCount)
        case converterUnavailable
        case recordingFailed(String)

        var errorDescription: String? {
            switch self {
            case let .invalidInputFormat(sampleRate, channels):
                return "The microphone format is unavailable (sampleRate=\(sampleRate), channels=\(channels))."
            case .converterUnavailable:
                return "The microphone audio could not be converted to 16 kHz mono Int16."
            case let .recordingFailed(detail):
                return "Meeting recording failed: \(detail)"
            }
        }
    }

    private static let samplesPerSegment = 10 * 60 * 16_000
    private let engine = AVAudioEngine()
    private let lifecycle = MeetingRecorderLifecycle()
    private var sink: MeetingWAVSink?
    private var observers: [NSObjectProtocol] = []
    private var tapInstalled = false
    var isRecording: Bool { lifecycle.isRecording }
    var onError: (@MainActor (Error) async -> Void)?

    /// Each tap owns an immutable format/converter pair for its entire lifetime.
    /// An in-flight old tap never reads a new route's converter from `self`.
    private struct InputPipeline {
        let format: AVAudioFormat
        let converter: PCM16Converter

        init(format: AVAudioFormat) throws {
            guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0 else {
                throw RecorderError.invalidInputFormat(sampleRate: format.sampleRate, channels: format.channelCount)
            }
            guard let converter = PCM16Converter(inputFormat: format) else {
                throw RecorderError.converterUnavailable
            }
            self.format = format
            self.converter = converter
        }
    }

    static func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
    }

    func start(in directory: URL) throws {
        guard lifecycle.beginRecording(), let recordingID = lifecycle.recordingID else {
            throw RecorderError.recordingFailed("The recorder is still busy with the previous recording.")
        }
        let session = AVAudioSession.sharedInstance()
        do {
            // Do not interrupt the call/media being recorded.
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .allowBluetooth])
            try session.setActive(true)
            let pipeline = try InputPipeline(format: engine.inputNode.outputFormat(forBus: 0))
            let sink = MeetingWAVSink(
                writer: try SegmentedWAVWriter(directory: directory, samplesPerSegment: Self.samplesPerSegment),
                onError: { [weak self] error in
                    Task { @MainActor in
                        guard let self, self.lifecycle.recordingID == recordingID else { return }
                        await self.onError?(error)
                    }
                })
            self.sink = sink
            installTap(pipeline: pipeline, sink: sink)
            installObservers(recordingID: recordingID)
            engine.prepare()
            try engine.start()
        } catch {
            // Claim the finalizer synchronously, before this throwing start can
            // return. A subsequent finish call awaits this SAME queued operation.
            _ = beginFinishing()
            throw error
        }
    }

    /// Await the actual WAV result (including prior append errors), not an error
    /// callback that the session might ignore after clearing its recording flag.
    func finishRecording() async throws {
        if let task = beginFinishing() { try await task.value }
    }

    private func beginFinishing() -> Task<Void, Error>? {
        if lifecycle.isRecording {
            if tapInstalled {
                engine.inputNode.removeTap(onBus: 0)
                tapInstalled = false
            }
            engine.stop()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
        }
        let finishingSink = sink
        return lifecycle.beginFinishing(finalize: {
            try await finishingSink?.finish()
        }, cleanup: { [self] in
            // The lifecycle remains busy until this main-actor cleanup returns.
            sink = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        })
    }

    private func installTap(pipeline: InputPipeline, sink: MeetingWAVSink) {
        engine.inputNode.installTap(onBus: 0, bufferSize: 1600, format: pipeline.format) { buffer, _ in
            guard let data = pipeline.converter.convert(buffer), !data.isEmpty else { return }
            // Only conversion/enqueuing occurs here. All disk writes/finalization
            // are on the sink's serial queue; late callbacks cannot reopen it.
            sink.append(data)
        }
        tapInstalled = true
    }

    private func installObservers(recordingID: UUID) {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main) { [weak self] notification in
            let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor in
                guard let self, self.lifecycle.recordingID == recordingID, let raw else { return }
                self.handleInterruption(raw)
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.lifecycle.recordingID == recordingID else { return }
                self.handleRouteChange()
            }
        })
    }

    private func handleInterruption(_ raw: UInt) {
        guard isRecording, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            engine.pause()
        case .ended:
            do {
                try AVAudioSession.sharedInstance().setActive(true)
                try engine.start()
            } catch {
                report(RecorderError.recordingFailed("could not resume after interruption: \(error.localizedDescription)"))
            }
        @unknown default:
            break
        }
    }

    private func handleRouteChange() {
        guard isRecording, let sink else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            let input = engine.inputNode
            if tapInstalled {
                input.removeTap(onBus: 0)
                tapInstalled = false
            }
            let pipeline = try InputPipeline(format: input.outputFormat(forBus: 0))
            installTap(pipeline: pipeline, sink: sink)
            if !engine.isRunning {
                engine.prepare()
                try engine.start()
            }
        } catch {
            report(RecorderError.recordingFailed("audio route changed and recording could not resume: \(error.localizedDescription)"))
        }
    }

    private func report(_ error: Error) {
        guard let recordingID = lifecycle.recordingID else { return }
        Task { @MainActor [weak self] in
            guard let self, self.lifecycle.recordingID == recordingID else { return }
            await self.onError?(error)
        }
    }
}
