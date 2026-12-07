import Foundation
import XCTest
@testable import OpTools

/// Fuzz pass over FileScope: random paths built from traversal pieces either fail or land
/// inside the root, lexically and after following links.
final class FileScopeFuzzTests: XCTestCase {
    /// Small deterministic generator (SplitMix64) so failures reproduce.
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static let pieces = [".", "..", "", "a", "b", "Inbox", "out", "in", "ghost", "...", "a..b", "..a", "%2e%2e", "~", "C:", "\\..",
                         "..\\..", "é", " ", "x.txt", "\u{202E}txt.exe", "//", "/", "./", "../", "\u{0}"]

    func randomPath(_ rng: inout Seeded) -> String {
        var path = Bool.random(using: &rng) ? "" : "/"
        for i in 0..<Int.random(in: 1...7, using: &rng) {
            if i > 0 { path += "/" }
            path += Self.pieces.randomElement(using: &rng)!
        }
        return path
    }

    func testLexicalFuzz() {
        let scope = FileScope(root: "/tmp/op-scope/work")
        var rng = Seeded(state: 20261207)
        var accepted = 0
        for _ in 0..<20_000 {
            let path = randomPath(&rng)
            guard let full = try? scope.resolve(path) else { continue }
            accepted += 1
            XCTAssertTrue(full == scope.root || full.hasPrefix(scope.root + "/"), "\(path) -> \(full)")
            let parts = full.split(separator: "/")
            XCTAssertFalse(parts.contains("..") || parts.contains("."), "\(path) -> \(full)")
            XCTAssertFalse(full.contains("\u{0}"), path)
        }
        XCTAssertGreaterThan(accepted, 1000)  // the fuzz must exercise the accepting side too
    }

    #if !os(Windows)
    func testLinkFuzz() throws {
        let fm = FileManager.default
        let dir = NSTemporaryDirectory() + "op-scope-fuzz-" + UUID().uuidString
        defer { try? fm.removeItem(atPath: dir) }
        let work = dir + "/work"
        try fm.createDirectory(atPath: work + "/Inbox/in", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: dir + "/outside", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: work + "/out", withDestinationPath: dir + "/outside")
        try fm.createSymbolicLink(atPath: work + "/Inbox/a", withDestinationPath: "../Inbox/in")
        try fm.createSymbolicLink(atPath: work + "/Inbox/ghost", withDestinationPath: dir + "/outside/none")
        try fm.createSymbolicLink(atPath: work + "/Inbox/b", withDestinationPath: "../../outside")
        let scope = FileScope(root: work)
        let realRoot = URL(fileURLWithPath: work).resolvingSymlinksInPath().path

        var rng = Seeded(state: 7)
        var accepted = 0
        for _ in 0..<5_000 {
            let path = randomPath(&rng)
            guard let full = try? scope.resolve(path) else { continue }
            accepted += 1
            // The deepest part that exists, with links followed, is inside the root.
            var probe = full
            while !fm.fileExists(atPath: probe), probe != "/" { probe = (probe as NSString).deletingLastPathComponent }
            let real = URL(fileURLWithPath: probe).resolvingSymlinksInPath().path
            XCTAssertTrue(real == realRoot || real.hasPrefix(realRoot + "/"), "\(path) -> \(full) -> \(real)")
            let parts = scope.display(full).split(separator: "/").map(String.init)
            XCTAssertFalse(parts.first == "out" || (parts.count > 1 && parts[0] == "Inbox" && ["b", "ghost"].contains(parts[1])), "\(path) -> \(full)")
        }
        XCTAssertGreaterThan(accepted, 200)
        XCTAssertNoThrow(try scope.resolve("Inbox/a/new.txt"))  // a link that stays inside works
        for bad in ["out", "out/secret.txt", "Inbox/b/x", "Inbox/ghost", "Inbox/a/../b/x"] {
            XCTAssertThrowsError(try scope.resolve(bad), bad)
        }
    }
    #endif
}
