import XCTest
@testable import OpVoice

final class WAVTests: XCTestCase {
    func testRoundTrip16kMono() throws {
        let samples: [Float] = (0..<1600).map { Float(sin(Double($0) * 0.1)) * 0.5 }
        let clip = try WAV.decode(WAV.encode16(samples))
        XCTAssertEqual(clip.samples.count, 1600)
        XCTAssertEqual(clip.durationMs, 100)
        for (a, b) in zip(clip.samples, samples) { XCTAssertEqual(a, b, accuracy: 1e-4) }
    }

    func testStereo48kIsConverted() throws {
        let stereo: [Float] = (0..<9600).map { $0 % 2 == 0 ? Float(0.25) : Float(0.75) }
        let clip = try WAV.decode(WAV.encode16(stereo, rate: 48_000, channels: 2))
        XCTAssertEqual(clip.samples.count, 1600)
        XCTAssertEqual(clip.samples[800], 0.5, accuracy: 1e-3)
    }

    func testRejectsOtherFiles() {
        XCTAssertThrowsError(try WAV.decode(Data("not a wav file at all".utf8))) { XCTAssertEqual($0 as? WAV.Error, .notWAV) }
        var eightBit = WAV.encode16([0, 0])
        eightBit[34] = 8 // bits per sample
        XCTAssertThrowsError(try WAV.decode(eightBit)) { XCTAssertEqual($0 as? WAV.Error, .unsupportedFormat(formatTag: 1, bits: 8)) }
    }
}
