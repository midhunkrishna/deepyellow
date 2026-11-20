import Foundation

/// The sentence that tells a user how much of an item's size other files share, and what removing the item alone frees.
public enum SharedSpaceNote {
    /// Smallest share of an item's size worth mentioning.
    public static let minimumFraction = 0.01
    /// Smallest shared size worth mentioning, in bytes.
    public static let minimumBytes: UInt64 = 100_000_000

    /// Whether `shared` is large enough to mention for an item of `size` bytes: at least 1% of it and at least 100 MB.
    public static func isWorthMentioning(size: UInt64, shared: UInt64) -> Bool {
        shared >= minimumBytes && Double(shared) >= Double(size) * minimumFraction
    }

    /// The note for one item, or nil when the shared part is too small to matter.
    ///
    /// A folder says "at least" because blocks shared only between files inside the folder are freed too.
    public static func text(size: UInt64, shared: UInt64, isFolder: Bool) -> String? {
        guard isWorthMentioning(size: size, shared: shared) else { return nil }
        let freed = Format.bytes(size > shared ? size - shared : 0)
        return "\(Format.bytes(size)), of which \(Format.bytes(shared)) is shared with other files. "
            + "Removing this alone frees \(isFolder ? "at least" : "about") \(freed)."
    }
}
