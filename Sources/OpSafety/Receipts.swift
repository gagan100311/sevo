import OpCore

/// Appends receipts to a sink with sequence numbers and a hash chain: each receipt holds the
/// previous receipt's hash, and its own hash covers everything except `hash` and `restorable`.
public actor ReceiptChain {
    private let sink: any ReceiptSink
    private var last: (sequence: Int, hash: String)?
    private var loaded = false

    public init(sink: any ReceiptSink) {
        self.sink = sink
    }

    /// Fills in `sequence`, `prevHash` and `hash`, then appends.
    @discardableResult
    public func append(_ draft: ActionReceipt) async throws -> ActionReceipt {
        if !loaded {
            if let previous = try await sink.lastReceipt() { last = (previous.sequence, previous.hash) }
            loaded = true
        }
        var receipt = draft
        receipt.sequence = (last?.sequence ?? -1) + 1
        receipt.prevHash = last?.hash ?? ActionReceipt.genesisHash
        receipt.hash = ""
        receipt.hash = try receipt.computeHash()
        try await sink.appendReceipt(receipt)
        last = (receipt.sequence, receipt.hash)
        return receipt
    }

    public enum Verification: Equatable, Sendable {
        case valid(count: Int)
        /// The first receipt whose hash, link or sequence does not check out.
        case broken(sequence: Int, reason: String)
    }

    /// Checks a full chain, in sequence order, from the first receipt, or from a checkpoint left by
    /// history retention (the first kept receipt must follow it and link to its hash).
    public static func verify(_ receipts: [ActionReceipt], from checkpoint: ReceiptCheckpoint? = nil) -> Verification {
        var previousHash = checkpoint?.hash ?? ActionReceipt.genesisHash
        let first = (checkpoint?.sequence ?? -1) + 1
        for (index, receipt) in receipts.sorted(by: { $0.sequence < $1.sequence }).enumerated() {
            if receipt.sequence != first + index { return .broken(sequence: receipt.sequence, reason: "gap before this receipt") }
            if receipt.prevHash != previousHash { return .broken(sequence: receipt.sequence, reason: "prevHash does not match") }
            guard let computed = try? receipt.computeHash(), computed == receipt.hash else {
                return .broken(sequence: receipt.sequence, reason: "content does not match its hash")
            }
            previousHash = receipt.hash
        }
        return .valid(count: receipts.count)
    }
}

/// Receipts in memory, for tests and previews.
public actor MemoryReceiptSink: ReceiptSink {
    public private(set) var receipts: [ActionReceipt] = []

    public init() {}

    public func appendReceipt(_ receipt: ActionReceipt) async throws { receipts.append(receipt) }

    public func lastReceipt() async throws -> ActionReceipt? { receipts.last }

    public func all() -> [ActionReceipt] { receipts }

    /// Test hook: replace a stored receipt (to simulate tampering).
    public func replace(at index: Int, with receipt: ActionReceipt) { receipts[index] = receipt }
}
