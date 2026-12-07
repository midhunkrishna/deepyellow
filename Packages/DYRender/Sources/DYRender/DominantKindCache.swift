import DYCore
import Foundation

/// Remembers the approximate per-directory kinds of one tree, so the linear pass runs once per tree and not once per frame.
public final class DominantKindCache {
    private weak var cachedTree: FileTree?
    private var cachedKinds: [UInt8] = []

    /// Creates an empty cache.
    public init() {}

    /// The approximate dominant kind of every directory in `tree`, computed on the first call for that tree.
    public func kinds(for tree: FileTree) -> [UInt8] {
        if cachedTree === tree { return cachedKinds }
        let kinds = TileColoring.approximateDominantKinds(tree)
        cachedTree = tree
        cachedKinds = kinds
        return kinds
    }

    /// A colouring for `tree` under `style`. Uses the style's own kinds when it has them, else the cached approximation.
    public func coloring(tree: FileTree, style: NodeStyle) -> TileColoring {
        TileColoring(tree: tree, style: style, dominantKind: style.dominantKind.isEmpty ? kinds(for: tree) : style.dominantKind)
    }
}
