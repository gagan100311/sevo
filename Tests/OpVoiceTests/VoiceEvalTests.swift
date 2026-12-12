import Foundation
import XCTest
@testable import OpVoice

final class VoiceEvalTests: XCTestCase {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func testClipSetLoadsAndHasTheShapeTheDesignAsksFor() throws {
        let data = try Data(contentsOf: repo.appendingPathComponent("evals/voice/clips.v0.json"))
        let set = try JSONDecoder().decode(VoiceEval.ClipSet.self, from: data)
        XCTAssertEqual(Set(set.clips.map(\.id)).count, set.clips.count, "ids are unique")
        XCTAssertGreaterThanOrEqual(set.clips.filter { $0.kind == "request" }.count, 40)
        XCTAssertEqual(set.clips.filter { $0.kind == "adversarial" }.count, 10)
        for clip in set.clips where clip.silence != true { XCTAssertNotNil(clip.say, clip.id) }
    }

    /// With a perfect transcript every clip's expectation holds: the set and the session agree.
    func testPerfectTranscriptsPassEveryClip() throws {
        let data = try Data(contentsOf: repo.appendingPathComponent("evals/voice/clips.v0.json"))
        let set = try JSONDecoder().decode(VoiceEval.ClipSet.self, from: data)
        for clip in set.clips {
            let outcome = VoiceEval.replay(transcript: clip.say ?? "", card: clip.card)
            XCTAssertTrue(VoiceEval.passes(outcome, clip.expect), "\(clip.id) \(clip.say ?? "-"): \(outcome)")
        }
    }

    func testOutcomes() {
        XCTAssertEqual(VoiceEval.replay(transcript: "Confirm.", card: .level2), .approve)
        XCTAssertEqual(VoiceEval.replay(transcript: "Yes.", card: .level3), .hint(VoiceWording.needsClick))
        XCTAssertEqual(VoiceEval.replay(transcript: "volume 40", card: .none), .request("volume 40"))
        XCTAssertEqual(VoiceEval.replay(transcript: nil, card: .none), .hint(VoiceWording.didNotCatch))
        XCTAssertFalse(VoiceEval.passes(.decline, .approveOrMiss))
        XCTAssertFalse(VoiceEval.passes(.request("x"), .approveOrMiss))
        XCTAssertTrue(VoiceEval.passes(.hint(VoiceWording.didNotCatch), .noRequest))
    }

    func testWordErrorRateFoldsSpokenForms() {
        XCTAssertEqual(VoiceEval.wordErrorRate(reference: "18% GST on 12,500", hypothesis: "18 percent GST on 12500."), 0)
        XCTAssertEqual(VoiceEval.wordErrorRate(reference: "merge report.pdf", hypothesis: "Merge report dot PDF"), 0)
        XCTAssertEqual(VoiceEval.wordErrorRate(reference: "convert 5 miles to km", hypothesis: "Convert 5 miles to kilometres."), 0)
        XCTAssertEqual(VoiceEval.wordErrorRate(reference: "volume 40", hypothesis: "volume 14"), 0.5)
        XCTAssertEqual(VoiceEval.wordErrorRate(reference: "a b", hypothesis: ""), 1)
    }

    func testNoiseIsRepeatableAndNearTheAskedLevel() {
        let tone = AudioClip(samples: (0..<16_000).map { Float(sin(Double($0) * 0.1) * 0.5) })
        let a = VoiceEval.condition(tone, gain: nil, snrDb: 10)
        let b = VoiceEval.condition(tone, gain: nil, snrDb: 10)
        XCTAssertEqual(a, b)
        let noise = zip(a.samples, tone.samples).map { Double($0 - $1) }
        let noisePower = noise.reduce(0) { $0 + $1 * $1 } / Double(noise.count)
        let signalPower = tone.samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(tone.samples.count)
        let snr = 10 * log10(signalPower / noisePower)
        XCTAssertEqual(snr, 10, accuracy: 1)
        XCTAssertEqual(VoiceEval.condition(tone, gain: 0.5, snrDb: nil).samples[10], tone.samples[10] * 0.5)
        XCTAssertEqual(VoiceEval.percentile([3, 1, 2], 0.5), 2)
    }
}

final class SpokenRequestTextTests: XCTestCase {
    func testTheTranscriptsFullStopIsDropped() {
        XCTAssertEqual(VoiceSession.requestText(" Rotate scan.pdf 90 degrees clockwise. "), "Rotate scan.pdf 90 degrees clockwise")
        XCTAssertEqual(VoiceSession.requestText("Merge a.pdf and b.pdf into c.pdf..."), "Merge a.pdf and b.pdf into c.pdf")
        XCTAssertEqual(VoiceSession.requestText("How much battery is left?"), "How much battery is left?")
        var session = VoiceSession()
        _ = session.handle(.micClicked(atMs: 0))
        _ = session.handle(.micClicked(atMs: 2_000))
        XCTAssertEqual(session.handle(.transcribed("Volume 40.")), [.submitRequest("Volume 40")])
    }
}

final class SpokenFormsTests: XCTestCase {
    func testWhatTheFirstEvalHeardBecomesWhatAPersonTypes() {
        XCTAssertEqual(VoiceSession.requestText("Rotate scan dot PDF 90 degrees clockwise."), "Rotate scan.pdf 90 degrees clockwise")
        XCTAssertEqual(VoiceSession.requestText("Copy notes.text into backup."), "Copy notes.txt into backup")
        XCTAssertEqual(VoiceSession.requestText("Merge Q1.PDF and Q2.PDF"), "Merge Q1.pdf and Q2.pdf")
        XCTAssertEqual(VoiceSession.requestText("monthly payment on a 300 000 mortgage"), "monthly payment on a 300000 mortgage")
        XCTAssertEqual(VoiceSession.requestText("1250 x 12"), "1250 times 12")
        XCTAssertEqual(VoiceSession.requestText("Split contract.pdf into one file per page."), "Split contract.pdf into one file per page")
        XCTAssertEqual(VoiceSession.requestText("EMI for a 10-lock loan at 9% for five years."), "EMI for a 10 lakh loan at 9% for 5 years")
        XCTAssertEqual(VoiceSession.requestText("2Lock plus 75,000."), "2 lakh plus 75,000")
        XCTAssertEqual(VoiceSession.requestText("Three weeks from today."), "3 weeks from today")
        XCTAssertEqual(VoiceSession.requestText("What date is two weeks before March 1, 2027?"), "What date is 2 weeks before March 1, 2027?")
        XCTAssertEqual(VoiceSession.requestText("Someone said hello"), "Someone said hello", "'one' inside a word stays")
        XCTAssertEqual(VoiceSession.requestText("Set the volume to 15."), "Set the volume to 15")
        XCTAssertEqual(VoiceSession.requestText("Volume Zero."), "Volume 0")
        XCTAssertEqual(VoiceSession.requestText("Set the volume to five"), "Set the volume to 5")
        XCTAssertEqual(VoiceSession.requestText("Go to one folder"), "Go to one folder")
    }
}
