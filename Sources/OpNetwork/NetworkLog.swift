import Foundation
import OpCore

/// In-memory sink for tests and previews.
public actor MemoryNetworkLog: NetworkLogSink {
    public private(set) var entries: [NetworkLogEntry] = []
    public init() {}
    public func record(_ entry: NetworkLogEntry) { entries.append(entry) }
}
