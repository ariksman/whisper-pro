import Foundation

protocol MeetingWAVWriting: AnyObject {
    func append(_ data: Data) throws
    func finish() throws
}

/// A single recording's disk queue. A tap captures this sink, never a mutable
/// recorder.writer belonging to a later recording.
final class MeetingWAVSink: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.prakashjoshipax.WhisperPro.meeting-wav-writer")
    private let writer: any MeetingWAVWriting
    private let onError: @Sendable (Error) -> Void
    // Admission is locked only while enqueuing, never during disk I/O. All
    // writer/error/result state below is confined to the serial writer queue.
    private let admission = NSLock()
    private var accepting = true
    private var firstError: Error?
    private var finalResult: Result<Void, Error>?

    init(writer: any MeetingWAVWriting, onError: @escaping @Sendable (Error) -> Void) {
        self.writer = writer
        self.onError = onError
    }

    func append(_ data: Data) {
        admission.withLock {
            guard accepting else { return }
            queue.async { [self] in
                guard firstError == nil else { return }
                do { try writer.append(data) }
                catch { firstError = error; onError(error) }
            }
        }
    }

    func finish() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            admission.withLock {
                accepting = false
                queue.async { [self] in
                    if let finalResult { continuation.resume(with: finalResult); return }
                    var finishError: Error?
                    do { try writer.finish() }
                    catch { finishError = error }
                    let result: Result<Void, Error>
                    if let error = firstError ?? finishError { result = .failure(error) }
                    else { result = .success(()) }
                    finalResult = result
                    continuation.resume(with: result)
                }
            }
        }
    }
}

final class SegmentedWAVWriter: MeetingWAVWriting {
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
        self.handle = nil
        do {
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: Self.header(pcmBytes: pcmByteCount))
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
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
