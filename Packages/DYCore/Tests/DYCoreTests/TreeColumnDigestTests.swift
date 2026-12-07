import XCTest
@testable import DYCore

/// Proves that tree layout and every stored column stay identical across changes to the builder's storage.
final class TreeColumnDigestTests: XCTestCase {
    /// Folds a sequence of integers into a running FNV-1a style digest, widening each to 64 bits.
    private func fold<S: Sequence>(_ values: S, into hash: inout UInt64) where S.Element: BinaryInteger {
        for value in values {
            hash = (hash ^ UInt64(truncatingIfNeeded: value)) &* 0x100000001b3
        }
        hash = (hash ^ 0xff) &* 0x100000001b3
    }

    /// A digest over every column and the metadata root path, independent of the offset column's integer width.
    static func digest(_ tree: FileTree) -> UInt64 {
        let test = TreeColumnDigestTests()
        var hash: UInt64 = 0xcbf29ce484222325
        let c = tree.columns
        test.fold(c.parent, into: &hash); test.fold(c.firstChild, into: &hash); test.fold(c.childCount, into: &hash)
        test.fold(c.allocated, into: &hash); test.fold(c.diskBytes, into: &hash); test.fold(c.logical, into: &hash)
        test.fold(c.privateBytes, into: &hash); test.fold(c.fileCount, into: &hash); test.fold(c.modified, into: &hash)
        test.fold(c.accessed, into: &hash); test.fold(c.flags, into: &hash); test.fold(c.kind, into: &hash)
        test.fold(c.inode, into: &hash); test.fold(c.nameOffset, into: &hash); test.fold(c.nameLength, into: &hash)
        test.fold(c.nameBytes, into: &hash)
        test.fold(tree.meta.rootPath.utf8, into: &hash)
        return hash
    }

    /// The default synthetic tree has the recorded digest.
    func testSyntheticDigest() {
        XCTAssertEqual(Self.digest(SyntheticTree.make()), 1439023293423864234)
    }

    /// The natural synthetic tree has the recorded digest.
    func testNaturalDigest() {
        XCTAssertEqual(Self.digest(SyntheticTree.make(natural: true)), 953305484947836750)
    }

    /// The 200,000-file scale tree has the recorded digest.
    func testScaleDigest() {
        XCTAssertEqual(Self.digest(ScaleTree.make(ScaleTreeShape(files: 200_000))), 5391538845035964911)
    }
}
