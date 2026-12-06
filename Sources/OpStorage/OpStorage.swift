import OpCore

public enum OpStorage {
    /// prevHash of the first receipt in a chain.
    public static let genesisHash = String(repeating: "0", count: 64)
}

public enum TaskStatus: String, Sendable, Codable, CaseIterable {
    case received, planning, awaitingApproval, running, succeeded, failed, cancelled
}

/// A user request and its lifecycle. Plans, receipts and outputs hang off the task id.
public struct TaskRecord: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var createdAt: Double
    public var updatedAt: Double
    public var input: String
    public var inputMode: String
    public var status: TaskStatus

    public init(id: String, createdAt: Double, updatedAt: Double? = nil, input: String, inputMode: String = "text", status: TaskStatus = .received) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.input = input
        self.inputMode = inputMode
        self.status = status
    }
}

public enum StoreError: Error, Sendable, Equatable {
    case open(String)
    case sql(String, code: Int32)
    case unavailable
}
