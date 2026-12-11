import Foundation
import OpJournal
import OpStorage

/// How long and how much the journal keeps (PRD 6.5; M7 retention controls). Stored in the
/// store's settings table; the defaults are the PRD's 30 days and 10 GB.
public struct RetentionSettings: Sendable, Hashable {
    public static let daysKey = "recovery.keepDays"
    public static let gigabytesKey = "recovery.maxGB"

    /// The choices the settings screens offer.
    public static let dayChoices = [7, 30, 90]
    public static let gigabyteChoices = [2, 5, 10, 25]
    public static let defaultDays = 30
    public static let defaultGigabytes = 10

    public var days: Int
    public var gigabytes: Int

    public init(days: Int = defaultDays, gigabytes: Int = defaultGigabytes) {
        self.days = days
        self.gigabytes = gigabytes
    }

    public var maxAge: TimeInterval { TimeInterval(days) * 86_400 }
    public var maxBytes: Int64 { Int64(gigabytes) * JournalLimits.gb }

    /// Reads the settings; a missing or unknown value falls back to the default.
    public static func load(from store: SQLiteStore) async throws -> RetentionSettings {
        let d = try await store.setting(daysKey).flatMap { Int($0) }
        let g = try await store.setting(gigabytesKey).flatMap { Int($0) }
        return RetentionSettings(days: d.flatMap { dayChoices.contains($0) ? $0 : nil } ?? defaultDays,
                                 gigabytes: g.flatMap { gigabyteChoices.contains($0) ? $0 : nil } ?? defaultGigabytes)
    }

    /// Saves the settings. Values outside the offered choices are refused.
    public func save(to store: SQLiteStore) async throws {
        guard Self.dayChoices.contains(days), Self.gigabyteChoices.contains(gigabytes) else {
            throw RecoveryError.badArguments("retention")
        }
        try await store.setSetting(Self.daysKey, String(days))
        try await store.setSetting(Self.gigabytesKey, String(gigabytes))
    }
}
