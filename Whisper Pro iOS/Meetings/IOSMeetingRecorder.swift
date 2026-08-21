import AVFoundation
import Foundation

final class IOSMeetingRecorder {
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

    // Receipt: 10 minutes * 60 seconds * 16,000 mono samples/second.
    private static let samplesPerSegment = 10 * 60 * 16_000
    private let engine = AVAudioEngine()
    private let writerQueue = DispatchQueue(label: "com.prakashjoshipax.WhisperPro.meeting-wav-writer")
    private var converter: PCM16Converter?
    private var writer: SegmentedWAVWriter?
    private var observers: [NSObjectProtocol] = []
    private var tapInstalled = false
    private(set) var isRecording = false
    var onError: ((Error) -> Void)?

    static func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
    }

    func start(in directory: URL) throws {
        guard !isRecording else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            // Mix with other apps' audio: activating WITHOUT .mixWithOthers interrupts
            // whatever is playing — including the call being recorded. Background
            // recording still survives lock screen because the engine keeps the
            // recording session active (UIBackgroundModes: audio).
            try session.setCategory(.record, mode: .spokenAudio, options: [.mixWithOthers, .allowBluetooth])
            try session.setActive(true)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw RecorderError.invalidInputFormat(sampleRate: format.sampleRate, channels: format.channelCount)
            }
            guard let converter = PCM16Converter(inputFormat: format) else {
                throw RecorderError.converterUnavailable
            }
            self.converter = converter
            writer = try SegmentedWAVWriter(directory: directory, samplesPerSegment: Self.samplesPerSegment)
            input.installTap(onBus: 0, bufferSize: 1600, format: format) { [weak self] buffer, _ in
                guard let self, let data = self.converter?.convert(buffer), !data.isEmpty else { return }
                self.writerQueue.async { [weak self] in
                    do { try self?.writer?.append(data) }
                    catch { self?.report(error) }
                }
            }
            tapInstalled = true
            installObservers()
            engine.prepare()
            try engine.start()
            isRecording = true
        } catch {
            if tapInstalled || writer != nil { stop() } else { cleanupAfterStop() }
            throw error
        }
    }

    func stop() {
        guard isRecording || writer != nil else { return }
        isRecording = false
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.stop()
        // Async, not sync: this can run on the main thread while the writer queue is
        // finishing a large append; a synchronous wait from here could deadlock.
        writerQueue.async { [weak self] in
            guard let self else { return }
            do { try self.writer?.finish() }
            catch { self.report(error) }
            self.writer = nil
            self.cleanupAfterStop()
        }
    }

    private func installObservers() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
            self?.handleInterruption(note)
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.handleRouteChange()
        })
    }

    private func handleInterruption(_ notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            // Only pause when a recording is actually running; otherwise the engine
            // would sit paused in a half-started state with no one to resume it.
            guard isRecording else { return }
            engine.pause()
        case .ended:
            guard isRecording else { return }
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
        guard isRecording, !engine.isRunning else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            // A route change can invalidate the tap's input format (e.g. Bluetooth
            // headphones disconnect); rebuilding the converter for the new format
            // keeps the WAV at a consistent 16 kHz instead of writing garbage frames.
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            if format.sampleRate > 0, format.channelCount > 0 {
                converter = PCM16Converter(inputFormat: format) ?? converter
            }
            try engine.start()
        } catch {
            report(RecorderError.recordingFailed("audio route changed and recording could not resume: \(error.localizedDescription)"))
        }
    }

    private func report(_ error: Error) {
        DispatchQueue.main.async { [weak self] in self?.onError?(error) }
    }

    private func cleanupAfterStop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        converter = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }
}

private final class SegmentedWAVWriter {
    private let directory: URL
    private let samplesPerSegment: Int
    private var segmentIndex = 0
    private var samplesInSegment = 0
    private var handle: FileHandle?
    private var pcmByteCount: UInt32 = 0

    init(directory: URL, samplesPerSegment: Int) throws {
        self.directory = directory
        self.samplesPerSegment = samplesPerSegment
        try openSegment()
    }

    func append(_ data: Data) throws {
        var offset = 0
        while offset < data.count {
            if samplesInSegment == samplesPerSegment {
                try closeSegment()
                segmentIndex += 1
                try openSegment()
            }
            let remainingBytes = (samplesPerSegment - samplesInSegment) * MemoryLayout<Int16>.size
            let byteCount = min(remainingBytes, data.count - offset)
            try handle?.write(contentsOf: data.subdata(in: offset..<(offset + byteCount)))
            pcmByteCount += UInt32(byteCount)
            samplesInSegment += byteCount / MemoryLayout<Int16>.size
            offset += byteCount
        }
    }

    func finish() throws {
        guard handle != nil else { return }
        try closeSegment()
    }

    private func openSegment() throws {
        let url = directory.appendingPathComponent(String(format: "mic-%03d.wav", segmentIndex))
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
        try handle?.write(contentsOf: Self.header(pcmBytes: 0))
        samplesInSegment = 0
        pcmByteCount = 0
    }

    private func closeSegment() throws {
        guard let handle else { return }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Self.header(pcmBytes: pcmByteCount))
        try handle.close()
        self.handle = nil
    }

    private static func header(pcmBytes: UInt32) -> Data {
        var data = Data()
        func ascii(_ value: String) { data.append(contentsOf: value.utf8) }
        func uint16(_ value: UInt16) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        func uint32(_ value: UInt32) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        ascii("RIFF"); uint32(36 + pcmBytes); ascii("WAVE")
        ascii("fmt "); uint32(16); uint16(1); uint16(1)
        uint32(16_000); uint32(32_000); uint16(2); uint16(16)
        ascii("data"); uint32(pcmBytes)
        return data
    }
}
