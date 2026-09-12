import Foundation
import CoreAudio
import AudioToolbox
import os

@available(macOS 14.4, *)
final class SystemAudioTapRecorder: @unchecked Sendable {
    private let logger = Logger(subsystem: "com.prakashjoshipax.whisperpro", category: "SystemAudioTapRecorder")
    private let ioQueue = DispatchQueue(label: "com.prakashjoshipax.whisperpro.meeting-system-audio", qos: .userInitiated)
    private let fileLock = NSLock()

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var audioFile: ExtAudioFileRef?
    private var tapFormat = AudioStreamBasicDescription()
    private var outputFormat = AudioStreamBasicDescription(
        mSampleRate: 16_000,
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 2,
        mFramesPerPacket: 1,
        mBytesPerFrame: 2,
        mChannelsPerFrame: 1,
        mBitsPerChannel: 16,
        mReserved: 0
    )
    private var isRunning = false

    deinit { stop() }

    func start(writingTo url: URL) throws {
        stop()
        do {
            let ownProcess = try processObjectID(for: getpid())
            let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [ownProcess])
            description.name = "Whisper Pro Meeting Audio"
            description.isPrivate = true
            description.muteBehavior = .unmuted

            try check(AudioHardwareCreateProcessTap(description, &tapID), operation: "AudioHardwareCreateProcessTap")
            try readTapFormat()
            try createAggregateDevice(tapUUID: description.uuid)
            try openOutputFile(at: url)
            try createIOProc()
            try check(AudioDeviceStart(aggregateDeviceID, ioProcID), operation: "AudioDeviceStart")
            isRunning = true
        } catch {
            stop()
            throw error
        }
    }

    func rotate(to url: URL) throws {
        fileLock.lock()
        defer { fileLock.unlock() }
        let replacement = try makeOutputFile(at: url)
        let previous = audioFile
        audioFile = replacement
        if let previous { ExtAudioFileDispose(previous) }
    }

    func stop() {
        if isRunning, aggregateDeviceID != kAudioObjectUnknown {
            let status = AudioDeviceStop(aggregateDeviceID, ioProcID)
            if status != noErr { logger.warning("AudioDeviceStop returned \(status, privacy: .public)") }
        }
        isRunning = false

        if let ioProcID, aggregateDeviceID != kAudioObjectUnknown {
            AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
        }
        ioProcID = nil

        fileLock.lock()
        if let audioFile { ExtAudioFileDispose(audioFile) }
        audioFile = nil
        fileLock.unlock()

        if aggregateDeviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
    }

    private func processObjectID(for pid: pid_t) throws -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var processID = pid
        var processObjectID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        try check(AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &processID,
            &size,
            &processObjectID
        ), operation: "resolve own process audio object")
        return processObjectID
    }

    private func readTapFormat() throws {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &tapFormat), operation: "read tap format")
        guard tapFormat.mFormatID == kAudioFormatLinearPCM,
              tapFormat.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              tapFormat.mBitsPerChannel == 32,
              tapFormat.mChannelsPerFrame > 0 else {
            throw SystemAudioTapError.unsupportedFormat
        }
    }

    private func createAggregateDevice(tapUUID: UUID) throws {
        let aggregateUID = "com.prakashjoshipax.whisperpro.meeting.\(UUID().uuidString)"
        let tapDictionary: [String: Any] = [
            kAudioSubTapUIDKey: tapUUID.uuidString,
            kAudioSubTapDriftCompensationKey: true
        ]
        let aggregateDictionary: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Whisper Pro Meeting Audio",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceTapListKey: [tapDictionary],
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceIsPrivateKey: true
        ]
        try check(
            AudioHardwareCreateAggregateDevice(aggregateDictionary as CFDictionary, &aggregateDeviceID),
            operation: "AudioHardwareCreateAggregateDevice"
        )
    }

    private func createIOProc() throws {
        var createdIOProcID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&createdIOProcID, aggregateDeviceID, ioQueue) { [weak self] _, inputData, _, _, _ in
            self?.consume(inputData)
        }
        try check(status, operation: "AudioDeviceCreateIOProcIDWithBlock")
        ioProcID = createdIOProcID
    }

    private func openOutputFile(at url: URL) throws {
        audioFile = try makeOutputFile(at: url)
    }

    private func makeOutputFile(at url: URL) throws -> ExtAudioFileRef {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        var file: ExtAudioFileRef?
        var format = outputFormat
        try check(ExtAudioFileCreateWithURL(
            url as CFURL,
            kAudioFileWAVEType,
            &format,
            nil,
            AudioFileFlags.eraseFile.rawValue,
            &file
        ), operation: "create meeting system-audio WAV")
        guard let file else { throw SystemAudioTapError.fileCreationFailed }
        let status = ExtAudioFileSetProperty(
            file,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &format
        )
        guard status == noErr else {
            ExtAudioFileDispose(file)
            throw SystemAudioTapError.coreAudio(operation: "set WAV client format", status: status)
        }
        return file
    }

    private func consume(_ list: UnsafePointer<AudioBufferList>) {
        // The tap may deliver interleaved (one buffer, frames * channels) or
        // non-interleaved (one buffer per channel) Float32 — handle both layouts.
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard buffers.count > 0, buffers[0].mData != nil else { return }

        let channels = Int(tapFormat.mChannelsPerFrame)
        let isNonInterleaved = tapFormat.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let inputFrames: Int
        if isNonInterleaved {
            inputFrames = Int(buffers[0].mDataByteSize) / MemoryLayout<Float32>.size
        } else {
            inputFrames = Int(buffers[0].mDataByteSize) / (MemoryLayout<Float32>.size * channels)
        }
        guard inputFrames > 0 else { return }

        func sample(frame: Int, channel: Int) -> Float {
            if isNonInterleaved {
                guard channel < buffers.count, let data = buffers[channel].mData else { return 0 }
                return data.assumingMemoryBound(to: Float32.self)[frame]
            }
            guard let data = buffers[0].mData else { return 0 }
            return data.assumingMemoryBound(to: Float32.self)[frame * channels + channel]
        }

        let ratio = outputFormat.mSampleRate / tapFormat.mSampleRate
        let outputFrames = Int(Double(inputFrames) * ratio)
        guard outputFrames > 0 else { return }
        var converted = [Int16](repeating: 0, count: outputFrames)
        for outputIndex in 0..<outputFrames {
            let sourcePosition = Double(outputIndex) / ratio
            let firstFrame = min(Int(sourcePosition), inputFrames - 1)
            let secondFrame = min(firstFrame + 1, inputFrames - 1)
            let fraction = Float(sourcePosition - Double(firstFrame))
            var mono: Float = 0
            for channel in 0..<channels {
                let first = sample(frame: firstFrame, channel: channel)
                let second = sample(frame: secondFrame, channel: channel)
                mono += first + fraction * (second - first)
            }
            mono /= Float(channels)
            converted[outputIndex] = Int16(max(-32_768, min(32_767, mono * 32_767)))
        }

        converted.withUnsafeMutableBytes { bytes in
            var output = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(bytes.count),
                    mData: bytes.baseAddress
                )
            )
            fileLock.lock()
            defer { fileLock.unlock() }
            guard let audioFile else { return }
            let status = ExtAudioFileWrite(audioFile, UInt32(outputFrames), &output)
            if status != noErr { logger.error("ExtAudioFileWrite returned \(status, privacy: .public)") }
        }
    }

    private func check(_ status: OSStatus, operation: String) throws {
        guard status == noErr else { throw SystemAudioTapError.coreAudio(operation: operation, status: status) }
    }
}

enum SystemAudioTapError: LocalizedError {
    case coreAudio(operation: String, status: OSStatus)
    case unsupportedFormat
    case fileCreationFailed

    var errorDescription: String? {
        switch self {
        case let .coreAudio(operation, status):
            return "System audio capture failed during \(operation) (OSStatus \(status))."
        case .unsupportedFormat:
            return "System audio capture returned an unsupported audio format."
        case .fileCreationFailed:
            return "System audio capture could not create its WAV file."
        }
    }
}
