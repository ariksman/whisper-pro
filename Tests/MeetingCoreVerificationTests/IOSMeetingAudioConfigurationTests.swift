import Foundation
import XCTest

/// AVAudioSession isn't available on a native macOS test destination. Inspect
/// the actual production call (not a second policy/defaults copy), then also
/// compile it against the iOS SDK. This is a static contract, not audio activation
/// or proof that a Bluetooth route/call will behave correctly on an iPhone.
final class IOSMeetingAudioConfigurationTests: XCTestCase {
    func testProductionCategoryAndModeSupportInputWithNonInterruptingMixing() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Whisper Pro iOS/Meetings/IOSMeetingRecorder.swift"))
        let pattern = #"try session\.setCategory\(\.(\w+),\s*mode:\s*\.(\w+),\s*options:\s*\[([^\]]+)\]\)"#
        let expression = try NSRegularExpression(pattern: pattern)
        let range = NSRange(source.startIndex..., in: source)
        let matches = expression.matches(in: source, range: range)
        XCTAssertEqual(matches.count, 1, "Inspect every actual meeting setCategory call; do not test a separate policy")
        let match = try XCTUnwrap(matches.first)
        func capture(_ index: Int) throws -> String {
            String(source[try XCTUnwrap(Range(match.range(at: index), in: source))])
        }
        // Apple: mixWithOthers explicitly supports playAndRecord/playback/multiRoute;
        // playAndRecord is the minimal one supporting this meeting's microphone.
        XCTAssertEqual(try capture(1), "playAndRecord")
        // Apple: default is supported with all categories; spokenAudio is playback-only.
        XCTAssertEqual(try capture(2), "default")
        let options = Set(try capture(3).split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        XCTAssertEqual(options, [".mixWithOthers", ".allowBluetooth"])
    }
}
