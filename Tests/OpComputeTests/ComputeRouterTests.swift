import XCTest
@testable import OpCompute

final class ComputeRouterTests: XCTestCase {
    let router = ComputeRouter(today: CivilDate(year: 2026, month: 12, day: 6))

    func value(_ prompt: String, file: StaticString = #filePath, line: UInt = #line) -> Double? {
        let a = router.answer(prompt)
        XCTAssertNotNil(a, "no answer for: \(prompt)", file: file, line: line)
        return a?.value
    }

    func assertValue(_ prompt: String, _ expected: Double, accuracy: Double = 0.0001,
                     file: StaticString = #filePath, line: UInt = #line) {
        guard let v = value(prompt, file: file, line: line) else { return }
        XCTAssertEqual(v, expected, accuracy: accuracy, prompt, file: file, line: line)
    }

    func assertDate(_ prompt: String, _ iso: String, file: StaticString = #filePath, line: UInt = #line) {
        let a = router.answer(prompt)
        XCTAssertEqual(a?.date?.iso, iso, prompt, file: file, line: line)
        if let a { XCTAssertTrue(a.text.contains(iso), a.text, file: file, line: line) }
    }

    // MARK: Eval tasks T016-T019

    func testGST() {
        let a = router.answer("18% GST on 12,500")
        XCTAssertEqual(a?.kind, .percentage)
        XCTAssertEqual(a?.value ?? 0, 2250, accuracy: 0.001)
        XCTAssertTrue(a?.text.contains("2,250") ?? false, a?.text ?? "")
        XCTAssertTrue(a?.text.contains("14,750") ?? false, a?.text ?? "")
    }

    func testEMI() {
        let a = router.answer("EMI for a 10 lakh loan at 9% for 5 years")
        XCTAssertEqual(a?.kind, .loan)
        XCTAssertEqual(a?.value ?? 0, 20758.36, accuracy: 0.01)
        XCTAssertTrue(a?.text.contains("20,758.36") ?? false, a?.text ?? "")
    }

    func testMonthlyPaymentWithoutTheWordLoan() {
        let a = router.answer("monthly payment on 500000 at 9% for 5 years")
        XCTAssertEqual(a?.kind, .loan)
        XCTAssertEqual(a?.value ?? 0, 10379.18, accuracy: 0.01)
    }

    func testMilesToKm() { assertValue("convert 5 miles to km", 8.04672) }

    func testDaysAfter() { assertDate("what date is 45 days after 6 December 2026?", "2027-01-20") }

    // MARK: Arithmetic

    func testArithmetic() {
        assertValue("2+2*3", 8)
        assertValue("what is (12.5 - 2.5) / 4", 2.5)
        assertValue("2^10", 1024)
        assertValue("10 x 5", 50)
        assertValue("calculate 7 times 6", 42)
        assertValue("100 divided by 8", 12.5)
        assertValue("-3 + 5", 2)
        assertValue("1,250 * 4 =", 5000)
        assertValue("2 ^ 3 ^ 2", 512)  // right-associative
    }

    func testDivisionByZeroIsNotAnswered() {
        XCTAssertNil(router.answer("5 / 0"))
    }

    // MARK: Percentages

    func testPercentages() {
        assertValue("15% of 200", 30)
        assertValue("what is 12.5 percent of 80", 10)
        assertValue("200 + 15%", 230)
        assertValue("200 minus 10%", 180)
        assertValue("20% off 1,500", 1200)
        assertValue("15 is what percent of 60", 25)
        assertValue("10% tip on 85", 8.5)
    }

    // MARK: Numbers

    func testIndianAndShortScales() {
        assertValue("2 lakh + 50k", 250_000)
        assertValue("1.5 crore / 3", 5_000_000)
        assertValue("10,00,000 - 1", 999_999)
    }

    // MARK: Units

    func testUnits() {
        assertValue("100 f to c", 37.7778, accuracy: 0.001)
        assertValue("0 c in f", 32)
        assertValue("5km in miles", 3.10686, accuracy: 0.0001)
        assertValue("convert 2.5 kg to lbs", 5.51156, accuracy: 0.0001)
        assertValue("how many cm in 3 feet", 91.44)
        assertValue("90 minutes to hours", 1.5)
        assertValue("100 km/h in mph", 62.1371, accuracy: 0.001)
        assertValue("1000 square feet to square metres", 92.90304)
        XCTAssertNil(router.answer("5 kg to km"))  // different dimensions
    }

    // MARK: Dates

    func testDates() {
        assertDate("3 weeks from today", "2026-12-27")
        assertDate("in 10 days", "2026-12-16")
        assertDate("2 months after 31 January 2027", "2027-03-31")
        assertDate("1 month after 31 January 2027", "2027-02-28")
        assertDate("100 days before 2027-01-01", "2026-09-23")
        assertDate("what day is 25 December 2026", "2026-12-25")
        XCTAssertTrue(router.answer("what day is 25 December 2026")?.text.contains("Friday") ?? false)
        assertDate("what is today's date", "2026-12-06")
        assertValue("how many days until 1 January", 26)
        assertValue("days between 1 March 2024 and 1 March 2025", 365)
        assertValue("how many days from 2026-02-01 to 2026-03-01", 28)
    }

    func testCivilDate() {
        XCTAssertEqual(CivilDate(year: 1970, month: 1, day: 1).daysSinceEpoch, 0)
        XCTAssertEqual(CivilDate(year: 2000, month: 3, day: 1).daysSinceEpoch, 11017)
        XCTAssertEqual(CivilDate(daysSinceEpoch: 11017), CivilDate(year: 2000, month: 3, day: 1))
        XCTAssertEqual(CivilDate(year: 1970, month: 1, day: 1).weekday, "Thursday")
        XCTAssertEqual(CivilDate(year: 2026, month: 12, day: 6).weekday, "Sunday")
        XCTAssertEqual(CivilDate(year: 2024, month: 1, day: 31).adding(months: 1).iso, "2024-02-29")
        XCTAssertEqual(CivilDate(year: 2027, month: 1, day: 15).adding(months: -2).iso, "2026-11-15")
        XCTAssertEqual(CivilDate(year: 1969, month: 12, day: 31).daysSinceEpoch, -1)
        XCTAssertEqual(CivilDate(daysSinceEpoch: -1).weekday, "Wednesday")
        for days in stride(from: -800_000, through: 800_000, by: 997) {
            XCTAssertEqual(CivilDate(daysSinceEpoch: days).daysSinceEpoch, days)
        }
        XCTAssertNil(CivilDate(iso: "2026-02-30"))
        XCTAssertEqual(CivilDate(iso: "2028-02-29")?.iso, "2028-02-29")
    }

    // MARK: Requests that must go to the planner

    func testOperatorRequestsAreNotAnswered() {
        for prompt in [
            "volume 40", "merge report.pdf and appendix.pdf into combined.pdf", "rotate scan.pdf 90 degrees clockwise",
            "move files in Downloads older than 90 days to the Trash", "what does page 1 of memo.pdf say?",
            "rename the photos in Trip to trip-001.jpg, trip-002.jpg and so on, oldest first",
            "list my calendar events for tomorrow", "set a timer for 10 minutes", "rename report 2024.pdf to final.pdf",
            "move the 3 largest files to Archive", "what is the capital of France", "battery", "",
            "delete files older than 30 days", "email the 2 invoices to Priya",
        ] {
            XCTAssertNil(router.answer(prompt), "unexpected answer for: \(prompt) -> \(router.answer(prompt)?.text ?? "")")
        }
    }

    // MARK: Formatting

    func testFormat() {
        XCTAssertEqual(Format.number(1234567.891), "1,234,567.891")
        XCTAssertEqual(Format.number(0.5), "0.5")
        XCTAssertEqual(Format.number(-1500), "-1,500")
        XCTAssertEqual(Format.money(20758.3567), "20,758.36")
        XCTAssertEqual(Format.money(2.999), "3")
        XCTAssertEqual(Format.number(-0.00001), "0")
    }
}
