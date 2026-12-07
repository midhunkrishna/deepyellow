import XCTest
import DYCore
import simd
@testable import DYRender

/// The drawing code must not redo whole-tree work per frame, and the shortcuts must not change what is drawn.
final class DrawingPathTests: XCTestCase {
    static let tree = SyntheticTree.make(scale: 0.4)
    static let lens = TreeLens(tree: tree)

    /// The pass as it was written before it read the columns through raw buffers.
    private func referenceKinds(_ tree: FileTree) -> [UInt8] {
        var result = tree.columns.kind
        let columns = tree.columns
        for index in stride(from: tree.count - 1, through: 0, by: -1) where columns.childCount[index] > 0 {
            let first = Int(columns.firstChild[index])
            var largest = first
            for child in first..<(first + Int(columns.childCount[index])) where columns.allocated[child] > columns.allocated[largest] { largest = child }
            result[index] = result[largest]
        }
        return result
    }

    private func model(viewPx: SIMD2<Double>) -> MapModel {
        let model = MapModel()
        model.setContent(lens: Self.lens, style: NodeStyle(colorMode: .kind, now: SyntheticTree.referenceNow), metric: .bytes,
                         selection: [], animated: false, viewPx: viewPx, scale: 2, now: 0)
        return model
    }

    private func sameTiles(_ a: SceneOutput, _ b: SceneOutput) -> Bool {
        a.tiles.count == b.tiles.count && a.hitNodes == b.hitNodes && a.hitRects == b.hitRects
            && zip(a.tiles, b.tiles).allSatisfy { $0.rect == $1.rect && $0.color == $1.color && $0.params == $1.params && $0.state == $1.state && $0.extra == $1.extra }
    }

    func testApproximateKindsMatchTheReferencePass() {
        XCTAssertEqual(TileColoring.approximateDominantKinds(Self.tree), referenceKinds(Self.tree))
    }

    func testKindCacheReusesTheListForOneTreeAndRecomputesForAnother() {
        let cache = DominantKindCache()
        let first = cache.kinds(for: Self.tree)
        let again = cache.kinds(for: Self.tree)
        let address = { (kinds: [UInt8]) in kinds.withUnsafeBufferPointer { $0.baseAddress } }
        XCTAssertEqual(address(first), address(again))
        let other = SyntheticTree.make(scale: 0.2)
        XCTAssertEqual(cache.kinds(for: other), TileColoring.approximateDominantKinds(other))
        XCTAssertEqual(cache.kinds(for: other).count, other.count)
    }

    func testColoringUsesTheStylesOwnKindsWhenItHasThem() {
        let own = [UInt8](repeating: 3, count: Self.tree.count)
        let coloring = DominantKindCache().coloring(tree: Self.tree, style: NodeStyle(dominantKind: own))
        XCTAssertEqual(coloring.dominantKind, own)
    }

    func testResizedLayoutSharesTheSortedListsAndPlacesTheSameRectsAsAFreshOne() {
        let lens = Self.lens
        let base = MapLayout(lens: lens, metric: .bytes, worldAspect: 1.6)
        let widest = (0..<lens.tree.count).max { lens.tree.columns.childCount[$0] < lens.tree.columns.childCount[$1] }.map { NodeID($0) } ?? 0
        _ = base.layout(parent: 0, start: 0, in: base.worldRect)
        _ = base.children(of: widest)
        for aspect in [1.2, 1.9] {
            let resized = base.resized(worldAspect: aspect, dominantKind: [])
            let fresh = MapLayout(lens: lens, metric: .bytes, worldAspect: aspect)
            XCTAssertEqual(resized.worldRect, WRect(0, 0, aspect, 1))
            XCTAssertEqual(resized.children(of: widest).ids, fresh.children(of: widest).ids)
            let a = resized.layout(parent: 0, start: 0, in: resized.worldRect), b = fresh.layout(parent: 0, start: 0, in: fresh.worldRect)
            XCTAssertEqual(a.tiles.map(\.rect), b.tiles.map(\.rect))
            XCTAssertEqual(a.tiles.map(\.node), b.tiles.map(\.node))
            XCTAssertEqual(resized.childRects(of: 0), fresh.childRects(of: 0))
        }
    }

    func testResizingTheViewDrawsTheSameSceneAsOpeningItAtThatSize() {
        let resized = model(viewPx: SIMD2(1600, 1000))
        _ = resized.buildScene(viewPx: SIMD2(1600, 1000), scale: 2, now: 0)
        for size in [SIMD2<Double>(1200, 1000), SIMD2(1900, 1000), SIMD2(1000, 1000)] {
            // A resize keeps the camera; framing the whole world on both sides compares the layouts alone.
            _ = resized.buildScene(viewPx: size, scale: 2, now: 0)
            resized.focus(on: 0, animated: false, viewPx: size, now: 0)
            let after = resized.buildScene(viewPx: size, scale: 2, now: 0)
            let freshModel = model(viewPx: size)
            _ = freshModel.buildScene(viewPx: size, scale: 2, now: 0)
            freshModel.focus(on: 0, animated: false, viewPx: size, now: 0)
            let fresh = freshModel.buildScene(viewPx: size, scale: 2, now: 0)
            XCTAssertTrue(sameTiles(after, fresh), "scene at \(size) differs after a resize")
        }
    }

    func testSceneInputCanBeBuiltOutsideTheModule() {
        let layout = MapLayout(lens: Self.lens, metric: .bytes, worldAspect: 1.6)
        let coloring = TileColoring(tree: Self.tree, style: NodeStyle(now: SyntheticTree.referenceNow), dominantKind: [])
        let input = SceneInput(layout: layout, coloring: coloring, camera: Camera.overview(world: layout.worldRect), viewPx: SIMD2(1600, 1000), scale: 2)
        XCTAssertGreaterThan(MapSceneBuilder(input).build().tiles.count, 0)
        XCTAssertTrue(input.selection.isEmpty)
        XCTAssertEqual(input.hover, noNode)
    }
}
