import OpCore

/// Local storage: SQLite store, Action Receipts (hash-chained) and the change journal.
/// The SQLite store lands in M1; the journal in M5.
public enum OpStorage {
    /// prevHash of the first receipt in a chain.
    public static let genesisHash = String(repeating: "0", count: 64)
}
