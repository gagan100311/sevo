import XCTest
@testable import OpSkills

final class OpSkillsSmokeTests: XCTestCase {
    func testModuleLinks() {
        XCTAssertEqual(OpSkills.manifestVersion, "0")
    }
}
