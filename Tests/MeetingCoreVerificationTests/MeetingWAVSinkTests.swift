import AVFoundation
import XCTest
@testable import MeetingCoreVerification

private final class FakeWAVWriter: MeetingWAVWriting {
    var appendError: Error?
    var finishError: Error?
    var writes = 0
    var closes = 0
    var ranOnMain = false
    func append(_ data: Data) throws {
        ranOnMain = ranOnMain || Thread.isMainThread
        writes += 1
        if let appendError { throw appendError }
    }
    func finish() throws {
        ranOnMain = ranOnMain || Thread.isMainThread
        closes += 1
        if let finishError { throw finishError }
    }
}

final class MeetingWAVSinkTests: XCTestCase {
    func testRealSegmentedWriterFinalizesEverySyntheticWAVBeforeReturning() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/test-fixtures/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sink = MeetingWAVSink(writer: try SegmentedWAVWriter(directory: root, samplesPerSegment: 160),
                                  onError: { _ in XCTFail("Synthetic WAV writes must succeed") })
        sink.append(Data(repeating: 0, count: 700))
        try await sink.finish()
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertEqual(files.map(\.lastPathComponent), ["mic-000.wav", "mic-001.wav", "mic-002.wav"])
        var frames: [Int64] = []
        for url in files {
            let file = try AVAudioFile(forReading: url)
            XCTAssertEqual(file.fileFormat.sampleRate, 16000)
            XCTAssertEqual(file.fileFormat.channelCount, 1)
            XCTAssertEqual(file.fileFormat.commonFormat, .pcmFormatInt16)
            frames.append(file.length)
        }
        XCTAssertEqual(frames, [160, 160, 30])
    }

    func testFinalizationErrorIsAwaitedNotMerelyReported() async throws {
        let writer = FakeWAVWriter()
        writer.finishError = NSError(domain: "SyntheticWriter", code: 42)
        let sink = MeetingWAVSink(writer: writer, onError: { _ in })
        do { try await sink.finish(); XCTFail("Must propagate the failed WAV header") }
        catch { XCTAssertEqual((error as NSError).code, 42) }
        XCTAssertEqual(writer.closes, 1)
        XCTAssertFalse(writer.ranOnMain)
    }

    func testPriorAppendFailurePreventsSuccessfulFinalization() async throws {
        let writer = FakeWAVWriter()
        writer.appendError = NSError(domain: "SyntheticDiskFull", code: 28)
        let sink = MeetingWAVSink(writer: writer, onError: { _ in })
        sink.append(Data([1, 0]))
        do { try await sink.finish(); XCTFail("An earlier disk failure cannot become success") }
        catch { XCTAssertEqual((error as NSError).code, 28) }
        XCTAssertEqual(writer.closes, 1, "Still close the failed recording")
    }

    func testFinishClosesAdmissionAndIsIdempotent() async throws {
        let writer = FakeWAVWriter()
        let sink = MeetingWAVSink(writer: writer, onError: { _ in })
        sink.append(Data([1, 0]))
        try await sink.finish()
        sink.append(Data([2, 0])) // A stale tap callback must not reopen/mutate the closed writer.
        try await sink.finish()
        XCTAssertEqual(writer.writes, 1)
        XCTAssertEqual(writer.closes, 1)
        XCTAssertFalse(writer.ranOnMain)
    }
}
