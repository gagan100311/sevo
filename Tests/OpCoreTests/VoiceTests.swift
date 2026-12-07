import XCTest
@testable import OpCore

final class VoiceTests: XCTestCase {
    func testCalmRepliesPass() {
        for reply in [
            "18% GST on ₹4,250 is ₹765, so ₹5,015 in total.",
            "Moved 14 screenshots to the Trash. You can restore them from Recovery for 30 days.",
            "I'm not sure. I couldn't find a passport expiry date in the files I can see.",
            "The ratio is 4.5, from report.pdf.",
            "Use a != b to compare them.",
            "Surely the total is 12.",
        ] {
            XCTAssertEqual(Voice.issues(in: reply), [], reply)
        }
    }

    func testEachIssueIsFound() {
        XCTAssertEqual(Voice.issues(in: "Done! 14 files moved."), [.exclamation])
        XCTAssertEqual(Voice.issues(in: "Moved 14 files 🎉"), [.emoji])
        XCTAssertEqual(Voice.issues(in: "Sure, the total is 12."), [.filler])
        XCTAssertEqual(Voice.issues(in: "I’d be happy to help. The total is 12."), [.filler])
        XCTAssertEqual(Voice.issues(in: "I'm Sevo, and the total is 12."), [.selfName])
        XCTAssertEqual(Voice.issues(in: "One. Two. Three. Four."), [.long])
        XCTAssertEqual(Voice.issues(in: String(repeating: "word ", count: 61)), [.long])
    }

    func testSentenceCount() {
        XCTAssertEqual(Voice.sentenceCount("One. Two"), 2)
        XCTAssertEqual(Voice.sentenceCount("Version 4.5 is out."), 1)
        XCTAssertEqual(Voice.sentenceCount("Is it? Yes."), 2)
    }

    func testFixedWordingAndInstruction() {
        XCTAssertEqual(Voice.irreversibleNotice, "This can't be undone.")
        XCTAssertLessThan(Voice.styleInstruction.split(separator: " ").count, 40)
    }
}
