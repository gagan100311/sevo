import Foundation
#if canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
#endif

/// Cloud files that are not on this computer yet: iCloud Drive "dataless" files on the Mac
/// and OneDrive "online-only" files on Windows. Reading one downloads it, so the indexer
/// never reads them: they are indexed by name only.
public enum CloudPlaceholder {
    public static let skipReason = "online only (not downloaded)"

    /// True when `path` is a placeholder whose content is not on this computer. Looks only
    /// at metadata, which never triggers a download.
    public static func isPlaceholder(_ path: String) -> Bool {
        #if canImport(Darwin)
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return info.st_flags & sfDataless != 0
        #elseif os(Windows)
        let attributes = path.replacingOccurrences(of: "/", with: "\\").withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard attributes != INVALID_FILE_ATTRIBUTES else { return false }
        return attributes & windowsPlaceholderMask != 0
        #else
        return false
        #endif
    }

    /// Makes reads on the calling thread fail instead of downloading a dataless file (macOS,
    /// TN3150). The scanner calls it before each scan, on the thread that scans; it is a
    /// second line of defence behind `isPlaceholder`.
    public static func preventDownloadsOnThisThread() {
        #if canImport(Darwin)
        _ = setiopolicy_np(iopolTypeMaterializeDataless, iopolScopeThread, iopolMaterializeDatalessOff)
        #endif
    }

    #if canImport(Darwin)
    /// `SF_DATALESS` from <sys/stat.h>.
    static let sfDataless: UInt32 = 0x4000_0000
    /// From <sys/resource.h>: IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
    /// IOPOL_MATERIALIZE_DATALESS_FILES_OFF.
    static let iopolTypeMaterializeDataless: Int32 = 3
    static let iopolScopeThread: Int32 = 1
    static let iopolMaterializeDatalessOff: Int32 = 1
    #endif

    /// FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS | FILE_ATTRIBUTE_RECALL_ON_OPEN | FILE_ATTRIBUTE_OFFLINE.
    static let windowsPlaceholderMask: UInt32 = 0x0040_0000 | 0x0004_0000 | 0x0000_1000
}
