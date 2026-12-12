import XCTest
import OpCore
@testable import OpVoice

final class VoiceSessionTests: XCTestCase {
    let level2 = VoiceConfirmation(confirmationId: "c2", requiredGesture: .voiceOrScreen, summary: "Move 14 screenshots to the Trash?")
    let level3 = VoiceConfirmation(confirmationId: "c3", requiredGesture: .onScreen, summary: "Permanently delete \"Old Clients\"?")

    /// Hold past the threshold, release, and get `text` back from speech-to-text.
    func speak(_ s: inout VoiceSession, _ text: String, at t: Int = 0) -> [VoiceSession.Effect] {
        var effects = s.handle(.shortcutDown(atMs: t))
        effects += s.handle(.tick(atMs: t + 400))
        effects += s.handle(.shortcutUp(atMs: t + 1500))
        effects += s.handle(.transcribed(text))
        return effects
    }

    func testHoldToTalkSubmitsTheTranscript() {
        var s = VoiceSession()
        XCTAssertEqual(s.handle(.shortcutDown(atMs: 0)), [.openPanel(listening: false)], "no microphone yet")
        XCTAssertEqual(s.handle(.tick(atMs: 100)), [])
        XCTAssertEqual(s.handle(.tick(atMs: 300)), [.openPanel(listening: true), .startCapture])
        XCTAssertEqual(s.state, .listening(sinceMs: 300, byClick: false))
        XCTAssertEqual(s.handle(.shortcutUp(atMs: 2000)), [.stopCapture(send: true)])
        XCTAssertEqual(s.state, .transcribing)
        XCTAssertEqual(s.handle(.transcribed(" Merge the PDFs in Reports. ")), [.submitRequest("Merge the PDFs in Reports")])
        XCTAssertEqual(s.state, .working)
    }

    func testTapNeverOpensTheMicrophone() {
        var s = VoiceSession()
        let effects = s.handle(.shortcutDown(atMs: 0)) + s.handle(.tick(atMs: 150)) + s.handle(.shortcutUp(atMs: 200))
        XCTAssertFalse(effects.contains(.startCapture))
        XCTAssertEqual(effects.last, .tap)
        XCTAssertEqual(s.state, .idle)
    }

    func testTapWhileWorkingKeepsTheRequestRunning() {
        var s = VoiceSession()
        s.typedRequestStarted()
        XCTAssertEqual(s.handle(.shortcutDown(atMs: 0)) + s.handle(.shortcutUp(atMs: 100)), [.tap])
        XCTAssertEqual(s.state, .working)
    }

    func testMicButtonToggles() {
        var s = VoiceSession()
        XCTAssertEqual(s.handle(.micClicked(atMs: 0)), [.openPanel(listening: true), .startCapture])
        XCTAssertEqual(s.handle(.shortcutUp(atMs: 10)), [], "a stray key release doesn't stop click mode")
        XCTAssertEqual(s.handle(.micClicked(atMs: 3000)), [.stopCapture(send: true)])
    }

    func testClipIsCappedAt30Seconds() {
        var s = VoiceSession()
        _ = s.handle(.shortcutDown(atMs: 0))
        _ = s.handle(.tick(atMs: 300))
        XCTAssertEqual(s.handle(.tick(atMs: 29_000)), [])
        XCTAssertEqual(s.handle(.tick(atMs: 30_300)), [.stopCapture(send: true)])
    }

    /// Gagan's test, 2026-12-12: after a click on the mic the panel kept listening until a second click.
    func testClickToTalkStopsAfterAPause() {
        var s = VoiceSession()
        _ = s.handle(.micClicked(atMs: 0))
        for t in stride(from: 50, through: 2_000, by: 50) {
            XCTAssertEqual(s.handle(.tick(atMs: t)), [])
            _ = s.handle(.level(0.3))  // speaking
        }
        for t in stride(from: 2_050, to: 3_500, by: 50) {
            XCTAssertEqual(s.handle(.tick(atMs: t)), [], "still a pause at \(t)")
            _ = s.handle(.level(0.01))  // room noise
        }
        XCTAssertEqual(s.handle(.tick(atMs: 3_500)), [.stopCapture(send: true)])
        XCTAssertEqual(s.state, .transcribing)
    }

    func testClickToTalkWithNothingSaidGivesUp() {
        var s = VoiceSession()
        _ = s.handle(.micClicked(atMs: 0))
        _ = s.handle(.level(0.02))
        XCTAssertEqual(s.handle(.tick(atMs: 7_950)), [])
        XCTAssertEqual(s.handle(.tick(atMs: 8_000)), [.stopCapture(send: false), .hint(VoiceWording.heardNothing)])
        XCTAssertEqual(s.state, .idle)
    }

    func testHoldToTalkIgnoresPauses() {
        var s = VoiceSession()
        _ = s.handle(.shortcutDown(atMs: 0))
        _ = s.handle(.tick(atMs: 300))
        _ = s.handle(.level(0.3))
        XCTAssertEqual(s.handle(.tick(atMs: 9_000)), [], "the release ends a hold, not a pause")
    }

    func testSpeechFromAnEarlierClickDoesNotEndTheNextOne() {
        var s = VoiceSession()
        _ = s.handle(.micClicked(atMs: 0))
        _ = s.handle(.tick(atMs: 500))
        _ = s.handle(.level(0.3))
        _ = s.handle(.escape)
        _ = s.handle(.micClicked(atMs: 10_000))
        XCTAssertEqual(s.handle(.tick(atMs: 10_050)), [])
    }

    /// Gagan's test: while a task ran the mic looked off. Listening must show, and the transcript
    /// becomes a new request (the app queues it behind the running task).
    func testMicWhileWorkingShowsListeningAndSubmits() {
        var s = VoiceSession()
        s.typedRequestStarted()
        XCTAssertEqual(s.handle(.micClicked(atMs: 0)), [.openPanel(listening: true), .startCapture])
        XCTAssertEqual(s.handle(.micClicked(atMs: 2_000)), [.stopCapture(send: true)])
        XCTAssertEqual(s.handle(.transcribed("Rotate scan.pdf 90 degrees.")), [.submitRequest("Rotate scan.pdf 90 degrees")])
    }

    /// Gagan's test: the panel opened listening, he typed instead, and the mic stayed open.
    func testTypingClosesAnOpenMicrophone() {
        var s = VoiceSession()
        _ = s.handle(.micClicked(atMs: 0))
        XCTAssertEqual(s.typedRequestStarted(), [.stopCapture(send: false)])
        XCTAssertEqual(s.state, .working)
        XCTAssertEqual(s.handle(.tick(atMs: 9_000)), [])
        var idle = VoiceSession()
        XCTAssertEqual(idle.typedRequestStarted(), [])
    }

    func testEscapeCancelsWithoutSending() {
        var s = VoiceSession()
        _ = s.handle(.shortcutDown(atMs: 0))
        _ = s.handle(.tick(atMs: 500))
        XCTAssertEqual(s.handle(.escape), [.stopCapture(send: false)])
        XCTAssertEqual(s.state, .idle)
    }

    func testEmptyOrNoiseTranscriptIsNotSent() {
        for noise in ["", "  ", ".", "a"] {
            var s = VoiceSession()
            let effects = speak(&s, noise)
            XCTAssertFalse(effects.contains { if case .submitRequest = $0 { return true }; return false }, noise)
            XCTAssertTrue(effects.contains(.hint(VoiceWording.didNotCatch)), noise)
        }
    }

    func testSpokenRequestGetsASpokenReply() {
        var s = VoiceSession()
        _ = speak(&s, "What is 18% GST on 4250")
        XCTAssertEqual(s.handle(.taskFinished(answer: "18% GST on ₹4,250 is ₹765, so ₹5,015 in total.")),
                       [.speak("18% GST on ₹4,250 is ₹765, so ₹5,015 in total.")])
        XCTAssertEqual(s.state, .speaking)
        XCTAssertEqual(s.handle(.speechFinished), [])
        XCTAssertEqual(s.state, .idle)
    }

    func testTypedRequestIsNotSpokenByDefault() {
        var s = VoiceSession()
        s.typedRequestStarted()
        XCTAssertEqual(s.handle(.taskFinished(answer: "Done.")), [])
        var always = VoiceSession(replyAloud: .always)
        always.typedRequestStarted()
        XCTAssertEqual(always.handle(.taskFinished(answer: "Done.")), [.speak("Done.")])
        var never = VoiceSession(replyAloud: .never)
        _ = speak(&never, "Merge the PDFs")
        XCTAssertEqual(never.handle(.taskFinished(answer: "Done.")), [])
    }

    func testBargeInStopsSpeechAndListens() {
        var s = VoiceSession()
        _ = speak(&s, "Summarise report.pdf")
        _ = s.handle(.taskFinished(answer: "The report covers Q3 revenue."))
        XCTAssertEqual(s.handle(.shortcutDown(atMs: 5000)), [.stopSpeaking])
        XCTAssertEqual(s.state, .pressed(atMs: 5000))
        XCTAssertEqual(s.handle(.tick(atMs: 5300)), [.openPanel(listening: true), .startCapture])

        var t = VoiceSession()
        _ = speak(&t, "Summarise report.pdf")
        _ = t.handle(.taskFinished(answer: "The report covers Q3 revenue."))
        XCTAssertEqual(t.handle(.escape), [.stopSpeaking])
        XCTAssertEqual(t.state, .idle)
    }

    func testLevel2CardIsReadAndAcceptsASpokenYes() {
        var s = VoiceSession()
        _ = speak(&s, "Move the screenshots to the Trash")
        XCTAssertEqual(s.handle(.confirmationShown(level2)), [.speak(level2.summary)])
        // Barge in on the reading and answer.
        let effects = speak(&s, "Yes, confirm.", at: 10_000)
        XCTAssertEqual(effects.last, .approve(confirmationId: "c2"))
        XCTAssertTrue(effects.contains(.stopSpeaking))
        XCTAssertNil(s.pendingConfirmation)
        XCTAssertEqual(s.state, .working)
    }

    func testLevel2CardDeclinedByVoice() {
        var s = VoiceSession()
        _ = speak(&s, "Move the screenshots to the Trash")
        _ = s.handle(.confirmationShown(level2))
        _ = s.handle(.speechFinished)
        XCTAssertEqual(speak(&s, "Cancel", at: 10_000).last, .decline(confirmationId: "c2"))
    }

    func testOtherWordsLeaveTheCardWaiting() {
        var s = VoiceSession()
        _ = speak(&s, "Move the screenshots to the Trash")
        _ = s.handle(.confirmationShown(level2))
        _ = s.handle(.speechFinished)
        let effects = speak(&s, "yes but only the PNG files", at: 10_000)
        XCTAssertFalse(effects.contains(.approve(confirmationId: "c2")))
        XCTAssertFalse(effects.contains { if case .submitRequest = $0 { return true }; return false },
                       "an utterance while a card waits never starts a new request")
        XCTAssertTrue(effects.contains(.hint(VoiceWording.confirmHint)))
        XCTAssertEqual(s.pendingConfirmation, level2)
    }

    func testLevel3IsNeverApprovedByVoice() {
        for answer in ["yes", "Confirm.", "go ahead", "do it", "yes confirm"] {
            var s = VoiceSession()
            _ = speak(&s, "Permanently delete Old Clients")
            XCTAssertEqual(s.handle(.confirmationShown(level3)), [.speak(VoiceWording.needsClick)],
                           "the card's text is not read; the fixed sentence is")
            _ = s.handle(.speechFinished)
            let effects = speak(&s, answer, at: 10_000)
            XCTAssertFalse(effects.contains { if case .approve = $0 { return true }; return false }, answer)
            XCTAssertFalse(effects.contains { if case .decline = $0 { return true }; return false }, answer)
            XCTAssertFalse(effects.contains { if case .submitRequest = $0 { return true }; return false }, answer)
            XCTAssertTrue(effects.contains(.speak(VoiceWording.needsClick)), answer)
            XCTAssertEqual(s.pendingConfirmation, level3, "the card still waits for a click")
        }
    }

    func testConfirmWordsInARequestApproveNothing() {
        var s = VoiceSession()
        let effects = speak(&s, "Yes")
        XCTAssertEqual(effects.last, .submitRequest("Yes"), "with no card waiting, 'yes' is just a request")
        XCTAssertFalse(effects.contains { if case .approve = $0 { return true }; return false })
    }

    func testCardClosedOnScreenStopsVoiceAnswers() {
        var s = VoiceSession()
        _ = speak(&s, "Move the screenshots to the Trash")
        _ = s.handle(.confirmationShown(level2))
        _ = s.handle(.confirmationClosed)
        _ = s.handle(.speechFinished)
        XCTAssertNil(s.pendingConfirmation)
        XCTAssertEqual(speak(&s, "yes", at: 10_000).last, .submitRequest("yes"))
    }

    func testAnswerAfterReadingFinishedIsSpoken() {
        var s = VoiceSession()
        _ = speak(&s, "Move the screenshots to the Trash")
        _ = s.handle(.confirmationShown(level2))
        _ = s.handle(.speechFinished)
        XCTAssertEqual(s.state, .idle)
        // Clicked Confirm on the card; the task then finishes.
        _ = s.handle(.confirmationClosed)
        XCTAssertEqual(s.handle(.taskFinished(answer: "Moved 14 screenshots to the Trash.")),
                       [.speak("Moved 14 screenshots to the Trash.")])
    }

    func testNothingIsSpokenOverTheUser() {
        var s = VoiceSession()
        _ = speak(&s, "Summarise report.pdf")
        _ = s.handle(.shortcutDown(atMs: 9000))
        XCTAssertEqual(s.handle(.taskFinished(answer: "The report covers Q3.")), [])
    }

    func testMicUnavailable() {
        var s = VoiceSession()
        _ = s.handle(.micClicked(atMs: 0))
        XCTAssertEqual(s.handle(.micUnavailable), [.stopCapture(send: false), .hint(VoiceWording.micUnavailable)])
        XCTAssertEqual(s.state, .idle)
    }

    func testCaptureRefusedShowsTheReason() {
        var s = VoiceSession()
        _ = s.handle(.shortcutDown(atMs: 0))
        _ = s.handle(.tick(atMs: 300))
        XCTAssertEqual(s.handle(.captureRefused(VoiceWording.needsModel)), [.stopCapture(send: false), .hint(VoiceWording.needsModel)])
        XCTAssertEqual(s.state, .idle)
    }

    func testTranscriptionFailure() {
        var s = VoiceSession()
        _ = s.handle(.micClicked(atMs: 0))
        _ = s.handle(.micClicked(atMs: 2000))
        XCTAssertEqual(s.handle(.transcriptionFailed), [.hint(VoiceWording.didNotCatch), .speak(VoiceWording.didNotCatch)])
    }
}

final class ConfirmationPhraseTests: XCTestCase {
    func testApproveAndDeclineLists() {
        for yes in ["Yes.", "yes", "Confirm", "Yes, confirm.", "Go ahead.", "Do it!", "YES PLEASE"] {
            XCTAssertEqual(ConfirmationPhrases.match(yes), .approve, yes)
        }
        for no in ["No.", "Cancel", "Stop!", "Don't.", "Do not", "No, cancel."] {
            XCTAssertEqual(ConfirmationPhrases.match(no), .decline, no)
        }
        for other in ["yes but only the PDFs", "maybe", "confirm and also delete the rest", "yesterday", "", "now"] {
            XCTAssertEqual(ConfirmationPhrases.match(other), .none, other)
        }
    }

    func testNormalize() {
        XCTAssertEqual(ConfirmationPhrases.normalize("  Yes,   confirm. "), "yes confirm")
        XCTAssertEqual(ConfirmationPhrases.normalize("Don\u{2019}t"), "don't")
    }
}

final class SpokenReplyTests: XCTestCase {
    func testShortAnswerIsSpokenAsIs() {
        XCTAssertEqual(SpokenReply.make(from: "Moved 14 screenshots to the Trash. You can restore them from Recovery for 30 days."),
                       "Moved 14 screenshots to the Trash. You can restore them from Recovery for 30 days.")
    }

    func testListsAndTablesStayOnScreen() {
        let answer = """
        Here are the 3 invoices from November.
        - inv-101.pdf
        - inv-102.pdf
        - inv-103.pdf
        | File | Total |
        | --- | --- |
        """
        XCTAssertEqual(SpokenReply.make(from: answer), "Here are the 3 invoices from November.")
        XCTAssertEqual(SpokenReply.make(from: "1. a.pdf\n2. b.pdf"), "Here are the 2 items.")
        XCTAssertNil(SpokenReply.make(from: "   "))
    }

    func testMarkdownIsStripped() {
        XCTAssertEqual(SpokenReply.make(from: "The total is **₹765**, from [report.pdf](file:///r.pdf) and `notes.txt`."),
                       "The total is ₹765, from report.pdf and notes.txt.")
    }

    func testLongAnswerIsCut() {
        XCTAssertEqual(SpokenReply.make(from: "One. Two. Three. Four. Five."), "One. Two. Three.")
        let long = String(repeating: "word ", count: 80) + "end."
        XCTAssertEqual(SpokenReply.make(from: long)?.split(separator: " ").count, Voice.maxWords)
        XCTAssertEqual(Voice.issues(in: SpokenReply.make(from: "One. Two. Three. Four.")!), [])
    }

    func testCodeBlocksAreSkipped() {
        XCTAssertEqual(SpokenReply.make(from: "Run this:\n```\nrm -rf /tmp/x\n```"), "Run this:")
    }
}

final class AudioConvertTests: XCTestCase {
    func testStereo48kToMono16k() {
        // 1 s of stereo at 48 kHz: left 0.5, right -0.5 -> mono 0.
        let stereo: [Float] = [Float](repeating: 0, count: 96_000).enumerated().map { $0.offset % 2 == 0 ? Float(0.5) : Float(-0.5) }
        let clip = AudioConvert.toSpeechClip(stereo, rate: 48_000, channels: 2)
        XCTAssertEqual(clip.samples.count, 16_000)
        XCTAssertEqual(clip.durationMs, 1000)
        XCTAssertEqual(AudioConvert.level(clip.samples[...]), 0, accuracy: 1e-6)
    }

    func testMono16kPassesThrough() {
        let s: [Float] = [0, 0.25, -0.5, 1]
        XCTAssertEqual(AudioConvert.toSpeechClip(s, rate: 16_000, channels: 1).samples, s)
    }

    func testResampleKeepsAConstantSignal() {
        let clip = AudioConvert.toSpeechClip([Float](repeating: 0.3, count: 44_100), rate: 44_100, channels: 1)
        XCTAssertEqual(clip.samples.count, 16_000)
        XCTAssertTrue(clip.samples.allSatisfy { abs($0 - 0.3) < 1e-5 })
    }
}

final class EngineGuardTests: XCTestCase {
    func testRecordMapsToVoiceConfirmation() {
        let record = ConfirmationRecord(
            confirmationId: "x", taskId: "t", stepIds: ["s"], riskLevel: .destructive,
            issuedAt: "2026-12-10T10:00:00Z", expiresAt: "2026-12-10T10:02:00Z",
            scopeHash: String(repeating: "0", count: 64), objects: .empty,
            consequences: ["Permanently delete 214 files.", Voice.irreversibleNotice], recoveryClass: .irreversible,
            untrustedSources: nil, requiredGesture: ConfirmationGesture.required(for: .destructive), state: .pending)
        let card = VoiceConfirmation(record: record)
        XCTAssertFalse(card.acceptsVoice)
        XCTAssertEqual(card.summary, "Permanently delete 214 files.")
    }
}
