import XCTest
@testable import OpCore

final class GroundingTests: XCTestCase {
    func testInventedTimeIsCaught() {
        let claims = AnswerGrounding.unsupported("The flight leaves at 14:00 according to trip.txt.",
                                                 sources: ["Flight AI 302 from Terminal 3. Seat 14C.", "what time does my flight leave?"])
        XCTAssertEqual(claims.map(\.text), ["14:00"])
    }

    func testTimeGivenInSourcesInAnotherFormPasses() {
        XCTAssertTrue(AnswerGrounding.unsupported("It opens at 9 am.", sources: ["Opening hours: 09:00 to 17:30."]).isEmpty)
        XCTAssertEqual(AnswerGrounding.unsupported("It opens at 9 am and closes at 6 pm.", sources: ["Opening hours: 09:00 to 17:30."]).map(\.text), ["6 pm"])
    }

    func testNumbersMatchAcrossSeparators() {
        let source = "Its summit is about 5,895 metres (19,341 ft) above sea level."
        XCTAssertTrue(AnswerGrounding.unsupported("About 5895 m (19,341 ft), per en.wikipedia.org.", sources: [source]).isEmpty)
        XCTAssertEqual(AnswerGrounding.unsupported("About 5,963 metres.", sources: [source]).map(\.text), ["5,963"])
    }

    func testInventedPopulationIsCaught() {
        let claims = AnswerGrounding.unsupported("According to the 2022 UK Census, the population of Varnhollow village is 250.",
                                                 sources: ["Varnhollow is a fictional village used in examples."])
        XCTAssertEqual(Set(claims.map(\.text)), ["2022", "250"])
    }

    func testSmallCountsAndNonNumbersAreAllowed() {
        XCTAssertTrue(AnswerGrounding.unsupported("There are 3 results; the second is best.", sources: ["x"]).isEmpty)
        XCTAssertTrue(AnswerGrounding.unsupported("Flight AI 302, seat 14C.", sources: ["Flight AI 302 from Terminal 3. Seat 14C."]).isEmpty)
    }

    func testOneStepArithmeticIsAllowed() {
        XCTAssertTrue(AnswerGrounding.unsupported("You have 15 leave days left (24 total - 9 used).",
                                                  sources: ["Annual leave: 24 days. Used so far: 9 days."]).isEmpty)
        XCTAssertEqual(AnswerGrounding.unsupported("You have 17 days left.", sources: ["Annual leave: 24 days. Used so far: 9 days."]).map(\.text), ["17"])
    }

    func testNumbersFromTheRequestAreAllowed() {
        XCTAssertTrue(AnswerGrounding.unsupported("No winner yet for 2030.", sources: ["who won the 2030 football World Cup?"]).isEmpty)
    }

    func testGuardedReplacesOnlyWhenNeeded() {
        XCTAssertEqual(AnswerGrounding.guarded("It was signed in 1648.", sources: ["signed in October 1648"]).answer, "It was signed in 1648.")
        XCTAssertEqual(AnswerGrounding.guarded("It was signed in 1649.", sources: ["signed in October 1648"]).answer, AnswerGrounding.notSure)
    }
}
