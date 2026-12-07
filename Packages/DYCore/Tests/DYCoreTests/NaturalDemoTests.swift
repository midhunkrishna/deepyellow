import XCTest
@testable import DYCore

/// Checks that the natural demo tree keeps the showcase and total, while the default tree is unchanged.
final class NaturalDemoTests: XCTestCase {
    /// Hashes every node's path, allocated bytes and modified time.
    static func digest(_ tree: FileTree) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for id in 0..<NodeID(tree.count) {
            let bytes = Array(tree.path(id).utf8) + withUnsafeBytes(of: tree.allocated(id), Array.init) + withUnsafeBytes(of: tree.modified(id), Array.init)
            for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        }
        return hash
    }

    private let plain = SyntheticTree.make()
    private let natural = SyntheticTree.make(natural: true)

    /// Maps each file path to its size.
    private func sizes(_ tree: FileTree, files only: Bool = true) -> [String: UInt64] {
        var result: [String: UInt64] = [:]
        for id in 0..<NodeID(tree.count) where !only || !tree.isDirectory(id) { result[tree.path(id)] = tree.allocated(id) }
        return result
    }

    /// The default tree matches the digest recorded before the natural option existed.
    func testDefaultTreeUnchanged() {
        XCTAssertEqual(plain.count, 48_692)
        XCTAssertEqual(plain.allocated(0), 294_082_738_283)
        XCTAssertEqual(NaturalDemoTests.digest(plain), 3_154_017_812_988_038_413)
    }

    /// The same seed gives the same natural tree, and another seed gives another.
    func testNaturalIsDeterministic() {
        XCTAssertEqual(NaturalDemoTests.digest(SyntheticTree.make(natural: true)), NaturalDemoTests.digest(natural))
        XCTAssertNotEqual(NaturalDemoTests.digest(SyntheticTree.make(seed: 7, natural: true)), NaturalDemoTests.digest(natural))
        XCTAssertNotEqual(NaturalDemoTests.digest(natural), NaturalDemoTests.digest(plain))
    }

    /// Every named showcase file keeps its path and size, and the total stays within 2%.
    func testShowcaseAndTotalKept() {
        let named = ["/Users/demo/Movies/wedding-final-master.mov", "/Users/demo/Movies/interview-raw.mp4", "/Users/demo/Documents/thesis-final.pages",
                     "/Users/demo/Developer/datasets/imagenet-subset.tar", "/Users/demo/Library/Containers/com.docker.docker/Data/Docker.raw",
                     "/Users/demo/Downloads/Ubuntu-24.04.iso", "/Users/demo/Downloads/Xcode_15.2.xip", "/Users/demo/Movies/Iceland 2023/C1001.mov",
                     "/Users/demo/Movies/Exports/cut_v1.mp4"]
        let before = sizes(plain), after = sizes(natural)
        for path in named {
            XCTAssertNotNil(before[path], path)
            XCTAssertEqual(after[path], before[path], path)
        }
        let ratio = Double(natural.allocated(0)) / Double(plain.allocated(0))
        XCTAssertEqual(ratio, 1, accuracy: 0.02)
    }

    /// Finds the directory with the most direct file children whose name matches.
    private func largestFolder(_ tree: FileTree, containing ext: String) -> [NodeID] {
        var best: [NodeID] = []
        for id in 0..<NodeID(tree.count) where tree.isDirectory(id) {
            let files = tree.children(id).filter { !tree.isDirectory($0) && tree.name($0).hasSuffix(ext) }
            if files.count > best.count { best = Array(files) }
        }
        return best
    }

    /// In the largest photo folder fewer than 2% of files share a size with a sibling.
    func testPhotoSizesAreNotUniform() {
        let photos = largestFolder(natural, containing: ".heic")
        XCTAssertGreaterThan(photos.count, 1_000)
        var counts: [UInt64: Int] = [:]
        for id in photos { counts[natural.allocated(id), default: 0] += 1 }
        let shared = counts.values.filter { $0 > 1 }.reduce(0, +)
        XCTAssertLessThan(Double(shared) / Double(photos.count), 0.02)
        let sorted = photos.map { natural.allocated($0) }.sorted()
        XCTAssertGreaterThan(Double(sorted[sorted.count * 99 / 100]) / Double(sorted[sorted.count / 2]), 2, "photos need a real tail")
    }

    /// Dates in the largest photo folder do not sit on an even lattice of days.
    func testDatesAreIrregular() {
        let photos = largestFolder(natural, containing: ".heic")
        let days = Set(photos.map { Int(natural.modified($0)) / 86_400 }).sorted()
        XCTAssertGreaterThan(days.count, 10)
        var gapCounts: [Int: Int] = [:]
        for index in 1..<days.count { gapCounts[days[index] - days[index - 1], default: 0] += 1 }
        let commonest = gapCounts.values.max() ?? 0
        XCTAssertLessThan(Double(commonest) / Double(days.count - 1), 0.2)
        let perDay = Dictionary(grouping: photos) { Int(natural.modified($0)) / 86_400 }.mapValues(\.count)
        XCTAssertGreaterThan(perDay.values.max() ?? 0, 3 * (photos.count / days.count), "some days must be bursts")
    }
}
