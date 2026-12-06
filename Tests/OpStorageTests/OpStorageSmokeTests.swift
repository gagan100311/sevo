import XCTest
@testable import OpStorage

final class OpStorageSmokeTests: XCTestCase {
    func testModuleLinks() {
        XCTAssertEqual(OpStorage.genesisHash.count, 64)
    }
}
