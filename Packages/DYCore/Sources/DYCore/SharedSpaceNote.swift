import Foundation

/// The sentence that tells a user what shared blocks do to an item's size.
public enum SharedSpaceNote {
    /// Where the scan stands on counting shared blocks once.
    public enum State: Sendable, Equatable {
        /// Sizes count each shared block once.
        case counted
        /// The background stage is still running, so sizes may count shared blocks more than once.
        case counting
        /// The stage did not run or was stopped. Nothing is said.
        case unavailable
    }

    /// Smallest share of a size worth mentioning.
    public static let minimumFraction = 0.01
    /// Smallest amount worth mentioning, in bytes.
    public static let minimumBytes: UInt64 = 100_000_000

    /// Whether `part` is at least 1% of `whole` and at least 100 MB.
    public static func isWorthMentioning(part: UInt64, of whole: UInt64) -> Bool {
        part >= minimumBytes && Double(part) >= Double(whole) * minimumFraction
    }

    /// The note for one item, or nil when sharing is too small to matter.
    ///
    /// - Parameters:
    ///   - size: The item's size as the tree reports it. Once counted, shared blocks are counted once.
    ///   - diskBytes: The size before shared blocks were counted once, which is what Finder shows.
    ///   - privateBytes: What removing the item alone frees.
    public static func text(size: UInt64, diskBytes: UInt64, privateBytes: UInt64, isFolder: Bool, state: State) -> String? {
        let mayShare = diskBytes > privateBytes ? diskBytes - privateBytes : 0
        switch state {
        case .unavailable:
            return nil
        case .counting:
            guard isWorthMentioning(part: mayShare, of: diskBytes) else { return nil }
            return "Sizes here may count shared blocks more than once. Counting them once now."
        case .counted:
            if isFolder {
                let extra = diskBytes > size ? diskBytes - size : 0
                guard isWorthMentioning(part: extra, of: diskBytes) else { return nil }
                return "\(Format.bytes(size)) on disk. Finder shows \(Format.bytes(diskBytes)) because files in here share blocks."
            }
            guard isWorthMentioning(part: mayShare, of: diskBytes) else { return nil }
            let freed = Format.bytes(privateBytes)
            if size >= diskBytes {
                return "\(Format.bytes(diskBytes)) file. It is counted here in full, and part of it is shared with other files. Removing this file alone frees \(freed)."
            }
            return "\(Format.bytes(diskBytes)) file. \(Format.bytes(size)) is counted here; the rest is shared with other files and counted once. Removing this file alone frees \(freed)."
        }
    }
}
