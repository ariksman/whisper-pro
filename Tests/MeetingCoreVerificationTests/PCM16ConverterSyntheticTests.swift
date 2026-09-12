import AVFoundation
import XCTest
@testable import MeetingCoreVerification

final class PCM16ConverterSyntheticTests: XCTestCase {
    private func buffer(rate: Double, channels: AVAudioChannelCount, interleaved: Bool = false) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                  channels: channels, interleaved: interleaved)!
        let frames = AVAudioFrameCount(rate / 10)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for item in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
            let samples = item.mData!.assumingMemoryBound(to: Float.self)
            for index in 0..<Int(frames * item.mNumberChannels) {
                samples[index] = Float(sin(2 * .pi * 440 * Double(index / Int(item.mNumberChannels)) / rate)) * 0.25
            }
        }
        return buffer
    }

    func testMonoStereoAndInterleavedRoutesProduceSixteenKilohertzPCM16() throws {
        for (rate, channels, interleaved) in [(16000.0, 1, false), (44100, 1, false),
                                              (48000, 2, false), (48000, 2, true)] {
            let input = buffer(rate: rate, channels: AVAudioChannelCount(channels), interleaved: interleaved)
            let converter = try XCTUnwrap(PCM16Converter(inputFormat: input.format))
            let data = try XCTUnwrap(converter.convert(input))
            XCTAssertEqual(data.count % 2, 0)
            XCTAssertGreaterThan(data.count, 0)
            XCTAssertLessThanOrEqual(data.count, 3200)
            XCTAssertTrue(data.contains { $0 != 0 })
            // AVAudioConverter buffers and primes resampling, so callback-sized
            // output is not callback-sized input. Check the entire second using
            // the same 2000-byte resampling edge tolerance as the iOS suite.
            var counts = [data.count]
            for _ in 1..<10 {
                counts.append(try XCTUnwrap(converter.convert(input)).count)
            }
            let total = counts.reduce(0, +)
            XCTAssertEqual(Double(total), 32000, accuracy: 2000)
            XCTAssertTrue(counts.allSatisfy { $0 > 0 && $0 % 2 == 0 })
            print("SYNTHETIC_PCM rate=\(rate) channels=\(channels) interleaved=\(interleaved) chunks=\(counts) oneSecondBytes=\(total)")
        }
    }

    func testRebuiltRouteDoesNotMutateTheOldConvertersFormat() throws {
        let oldBuffer = buffer(rate: 48000, channels: 2)
        let old = try XCTUnwrap(PCM16Converter(inputFormat: oldBuffer.format))
        let newBuffer = buffer(rate: 16000, channels: 1)
        let rebuilt = try XCTUnwrap(PCM16Converter(inputFormat: newBuffer.format))
        // An in-flight old tap owns its old converter; constructing the new tap
        // cannot retarget it to a different sample rate/channel layout.
        XCTAssertNotNil(old.convert(oldBuffer))
        XCTAssertNotNil(rebuilt.convert(newBuffer))
        XCTAssertNotNil(old.convert(oldBuffer))
    }

    func testEmptyBufferProducesNoAudio() throws {
        let input = buffer(rate: 48000, channels: 2)
        input.frameLength = 0
        let converter = try XCTUnwrap(PCM16Converter(inputFormat: input.format))
        XCTAssertNil(converter.convert(input))
    }
}
