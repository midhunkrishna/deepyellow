import Foundation

/// The pixel widths of the ledger bar's segments, scaled so they never add up to more than the bar.
struct LedgerBarLayout: Equatable {
    var visible: Double
    var hidden: Double
    var remainder: Double
    var staged: Double

    /// Lays out visible, hidden and remainder bytes as shares of `total`, inside a bar `width` wide.
    ///
    /// When the three shares add up to more than the whole (a scan that holds more than the volume reports as used),
    /// they are scaled down together. Every width is at least 0. Staged bytes are drawn over the visible part and
    /// never wider than it.
    init(width: Double, total: UInt64, visible: UInt64, hidden: UInt64, remainder: Int64?, staged: UInt64) {
        let whole = Double(max(1, total))
        let shares = [Double(visible) / whole, Double(hidden) / whole, Double(max(0, remainder ?? 0)) / whole]
        let sum = shares.reduce(0, +)
        let scale = sum > 1 ? 1 / sum : 1
        let room = max(0, width)
        let widths = shares.map { max(0, $0 * scale * room) }
        self.visible = widths[0]
        self.hidden = widths[1]
        self.remainder = widths[2]
        self.staged = min(widths[0], max(0, Double(staged) / whole * scale * room))
    }

    /// The combined width of the three filled segments.
    var filled: Double { visible + hidden + remainder }
}
