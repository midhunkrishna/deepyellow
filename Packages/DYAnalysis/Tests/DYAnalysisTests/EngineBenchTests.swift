import DYCore
import Foundation
import XCTest
@testable import DYAnalysis

/// Times the earlier and current engines side by side on one large generated tree. Runs only when `DY_ENGINE_BENCH` is set to a file count.
final class EngineBenchTests: XCTestCase {
    /// The best of `repeats` runs of `body`, in milliseconds.
    private func best(_ repeats: Int = 5, _ body: () -> Void) -> Double {
        (0..<repeats).map { _ in
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        }.min() ?? 0
    }

    /// A copy of `tree` whose names are stored in node order, so a name scan reads memory front to back.
    private func nameOrderedCopy(_ tree: FileTree) -> FileTree {
        let columns = tree.columns
        let builder = TreeBuilder(rootPath: tree.name(0))
        for index in 1..<tree.count {
            let record = NodeRecord(allocated: columns.allocated[index], logical: columns.logical[index], privateBytes: columns.privateBytes[index],
                                    modified: columns.modified[index], accessed: columns.accessed[index], flags: NodeFlags(rawValue: columns.flags[index]),
                                    kind: FileKind(rawValue: columns.kind[index]) ?? .other, inode: columns.inode[index])
            tree.withName(NodeID(index)) { _ = builder.add(parent: columns.parent[index], name: $0, record: record, rollup: false) }
        }
        return builder.freeze(meta: tree.meta)
    }

    func testEarlierAgainstCurrent() throws {
        let files = Int(ProcessInfo.processInfo.environment["DY_ENGINE_BENCH"] ?? "") ?? 0
        try XCTSkipIf(files == 0, "set DY_ENGINE_BENCH to a file count")
        var tree = ScaleTree.make(ScaleTreeShape(files: files))
        if ProcessInfo.processInfo.environment["DY_ENGINE_BENCH_ORDERED"] != nil { tree = nameOrderedCopy(tree) }
        let lens = TreeLens(tree: tree)
        let columns = tree.columns
        let sequential = (1..<tree.count).filter { columns.nameOffset[$0] == columns.nameOffset[$0 - 1] + UInt64(columns.nameLength[$0 - 1]) }.count
        print("bench names stored in node order: \(Double(sequential) / Double(tree.count)), average length \(Double(columns.nameBytes.count) / Double(tree.count))")
        let context = QueryContext(now: Int32(SyntheticTree.referenceNow))
        for text in (ProcessInfo.processInfo.environment["DY_ENGINE_BENCH_QUERIES"]?.split(separator: "|").map(String.init) ?? ["name:cache", "node_modules/", "path:cache", "size>100mb age>1y kind:video"]) {
            let query = Query.parse(text)
            print("bench query '\(text)': old \(best { _ = OldQueryEngine.matches(query, tree: tree, context: context, isCancelled: { false }) }) ms,"
                  + " new \(best { _ = QueryEngine.matches(query, tree: tree, context: context, isCancelled: { false }) }) ms")
        }
        print("bench spectrum: old \(best { _ = OldSpectrumEngine.compute(lens: lens, under: 0) }) ms, new \(best { _ = SpectrumEngine.compute(lens: lens, under: 0) }) ms")
        print("bench field: old \(best { _ = OldFieldEngine.compute(lens: lens, under: 0, clock: .modified, maxPoints: 150_000) }) ms,"
              + " new \(best { _ = FieldEngine.compute(lens: lens, under: 0, clock: .modified, maxPoints: 150_000) }) ms")
    }
}
