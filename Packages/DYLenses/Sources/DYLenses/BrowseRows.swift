import DYCore
import DYWorkspace
import Foundation

/// The rows of one Miller column: at most `limit` children, and how many were left out.
struct BrowseRows {
    /// The most rows one column draws, so a huge folder cannot stall the view.
    static let limit = 2_000

    /// The children drawn, largest first.
    let shown: [NodeID]
    /// How many children are not drawn.
    let hidden: Int
    /// The size of the largest child, for the bar scale.
    let topSize: Double

    /// Cuts a sorted child list to the row limit.
    init(children: [NodeID], lens: TreeLens, limit: Int = BrowseRows.limit) {
        shown = children.count > limit ? Array(children.prefix(limit)) : children
        hidden = max(children.count - limit, 0)
        topSize = Double(max(children.first.map { lens.size[Int($0)] } ?? 1, 1))
    }

    /// The text of the closing row, or nil when every child is drawn.
    var moreText: String? { hidden > 0 ? "and \(Format.count(UInt64(hidden))) more, sorted by size" : nil }
}

/// Remembers the rows of a column by (lens identity, parent, metric), so `body` never sorts a folder again.
final class BrowseRowsCache {
    private var key: Key?
    private var rows: BrowseRows?

    /// What a cached column depends on.
    private struct Key: Equatable {
        let lens: ObjectIdentifier
        let parent: NodeID
        let metric: Metric
    }

    /// The rows for a column, computed only when the lens, folder or metric changed.
    func rows(lens: TreeLens, parent: NodeID, metric: Metric) -> BrowseRows {
        let wanted = Key(lens: ObjectIdentifier(lens), parent: parent, metric: metric)
        if wanted == key, let rows { return rows }
        let fresh = BrowseRows(children: lens.visibleChildren(of: parent), lens: lens)
        key = wanted
        rows = fresh
        return fresh
    }
}
