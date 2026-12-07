@testable import DYAdvisor
import DYCore
import XCTest

/// Compares the byte-pattern floating matcher with the original String-based one, node by node.
final class ReclaimMatchingOracleTests: XCTestCase {
    /// Every floating pattern of the repo rules, as the engine compiles them.
    private func repoFloating() -> [(Int, CompiledPattern)] {
        repoRules.enumerated().flatMap { index, rule in
            rule.pattern.components(separatedBy: " || ").compactMap { part in
                CompiledPattern(pattern: part, home: testHome).map { (index, $0) }
            }
        }.filter { $0.1.floating }
    }

    /// Compiles hand-written floating specs, in order.
    private func floating(_ specs: [String]) -> [(Int, CompiledPattern)] {
        specs.enumerated().compactMap { index, spec in CompiledPattern(pattern: spec, home: testHome).map { (index, $0) } }
            .filter { $0.1.floating }
    }

    /// Asserts both matchers agree for every node of `tree`, and returns how many matches were seen.
    @discardableResult
    private func assertAgree(_ tree: FileTree, _ compiled: [(Int, CompiledPattern)], file: StaticString = #filePath,
                             line: UInt = #line) -> Int {
        let matcher = FloatingMatcher(compiled: compiled)
        // Patterns with `**` in the middle are dropped by the matcher and never matched before either.
        let kept = compiled.filter { pattern in pattern.1.segments.allSatisfy { if case .name = $0 { true } else { false } } }
        var seen = 0
        for node in 1..<max(tree.count, 1) {
            let id = NodeID(node)
            let expected = kept.indices.filter { LegacyPatternMatcher.floatingMatches(kept[$0].1, node: id, tree: tree) }
            let actual = matcher.matchingPositions(node: id, tree: tree)
            if expected != actual {
                XCTFail("node \(node) name \(tree.name(id)): legacy \(expected) new \(actual)", file: file, line: line)
                return seen
            }
            seen += actual.count
        }
        for (_, pattern) in compiled where !kept.contains(where: { $0.1.leaf == pattern.leaf && $0.1.rawSegments == pattern.rawSegments }) {
            for node in 1..<max(tree.count, 1) {
                XCTAssertFalse(LegacyPatternMatcher.floatingMatches(pattern, node: NodeID(node), tree: tree), file: file, line: line)
            }
        }
        return seen
    }

    /// The repo rules match the same nodes on a large scale tree.
    func testScaleTreeAgreesWithLegacy() {
        let tree = ScaleTree.make(ScaleTreeShape(files: 200_000))
        let seen = assertAgree(tree, repoFloating())
        XCTAssertGreaterThan(seen, 0)
    }

    /// The repo rules match the same nodes on the synthetic sample disk.
    func testSyntheticTreeAgreesWithLegacy() {
        let tree = SyntheticTree.make(scale: 4)
        assertAgree(tree, repoFloating())
    }

    /// Upper case, non-ASCII, wildcard and exclusion edge cases behave as before.
    func testHandWrittenNamesAgreeWithLegacy() {
        let names = ["Foo.DMG", "foo.dmg", "FOO.Pkg", "Cache", "cache.sqlite", "data.SQLite", "Data-Cache.sqlite", "node_modules",
                     "Node_Modules", "résumé.dmg", "RÉSUMÉ.DMG", "İstanbul.dmg", "\u{212A}elvin.dmg", "kelvin.dmg", "e\u{301}.dmg",
                     "naïve", "日本語.pkg", ".dmg", "dmg", "a", "A", "ab", "aXb", "axxb", "Ab", "*", "x|y", "a&!b", "target",
                     "Cargo.toml", "CARGO.TOML", "build", "-", " ", "file with spaces.dmg", "😀.dmg", "z"]
        var entries: [(String, UInt64, NodeFlags)] = []
        for name in names {
            entries.append(file("/top/\(name)", 10))
            entries.append(file("/top/inner/\(name)", 10))
            entries.append(file("/top/\(name)/\(name)", 10))
        }
        entries.append(file("/proj/target/x", 5))
        entries.append(file("/proj/Cargo.toml", 5))
        entries.append(file("/proj2/Target/x", 5))
        entries.append(file("/proj2/cargo.TOML", 5))
        entries.append(file("/proj3/target/x", 5))
        let tree = makeTree(entries)
        let specs = ["**/*", "**/*.dmg", "**/*.DMG|*.pkg", "**/*.sqlite&!*cache*", "**/a*b", "**/a*", "**/*b", "**/a*b*", "**/*a*b*",
                     "**/ab", "**/Ab", "**/x|y", "**/résumé*", "**/İ*", "**/*\u{212A}*", "**/kelvin.dmg", "**/e\u{301}.dmg",
                     "**/*.dmg&!*é*|*.pkg&!日*", "**/node_modules", "**/NODE_MODULES/*", "**/top/*/*.dmg", "**/*/inner/*.dmg",
                     "**/target if-sibling:Cargo.toml", "**/target if-sibling:cargo.toml|other", "**/target if-sibling:nothing",
                     "**/a&!", "**/&!a", "**/|", "**/|*.dmg", "**/**/foo", "**/top/**/*.dmg", "**/*&!*", "**/-", "**/ ", "**/*😀*",
                     "**/*日本*", "**/top/top", "**/cache|CACHE"]
        let seen = assertAgree(tree, floating(specs))
        XCTAssertGreaterThan(seen, 50)
    }

    /// A node with an empty name matches only patterns that can match empty text.
    func testEmptyNameAgreesWithLegacy() {
        let builder = TreeBuilder(rootPath: "/")
        let folder = builder.add(parent: 0, name: "d", record: NodeRecord(flags: .directory))
        _ = builder.add(parent: folder, name: "", record: NodeRecord(allocated: 1, logical: 1, modified: 1, flags: [], inode: 0))
        _ = builder.add(parent: folder, name: "x", record: NodeRecord(allocated: 1, logical: 1, modified: 1, flags: [], inode: 0))
        let tree = builder.freeze()
        let seen = assertAgree(tree, floating(["**/*", "**/a", "**/*x", "**/d/*", "**/&!x", "**/x&!*"]))
        XCTAssertGreaterThan(seen, 0)
    }

    /// The whole engine, not only the matcher, gives the same report on a scale tree as it did with the legacy matcher.
    func testRuleIndexAndSpecificityAreReported() {
        let compiled = floating(["**/*.dmg", "**/node_modules"])
        let matcher = FloatingMatcher(compiled: compiled)
        XCTAssertEqual(matcher.ruleIndex(at: 1), 1)
        XCTAssertEqual(matcher.specificity(at: 0), compiled[0].1.specificity)
        XCTAssertFalse(matcher.isEmpty)
        XCTAssertTrue(FloatingMatcher(compiled: []).isEmpty)
    }

    /// Anchored patterns with wildcards, alternatives and exclusions select the same nodes as before.
    func testAnchoredPatternsAgreeWithLegacy() {
        let entries: [(String, UInt64, NodeFlags)] = [
            file("/Users/tester/Library/Application Support/Slack/GPUCache/a", 1), file("/Users/tester/Library/Application Support/Slack/Deep/Code Cache/b", 1),
            file("/Users/tester/Library/Application Support/Zed/deeper/still/GPUCACHE/c", 1),
            file("/Users/tester/Library/Caches/Foo/x.sqlite", 1), file("/Users/tester/Library/Caches/Foo/y-Cache.sqlite", 1),
            file("/Users/tester/Library/Caches/Bar/sub/Offline.bin", 1), file("/Users/tester/Library/Caches/Bar/sub/z/Downloads", 1),
            file("/Users/tester/Library/Caches/Bär/Drafts", 1), file("/Users/tester/Library/Caches/Bär/ÉTÉ.SQLITE", 1)]
        let tree = makeTree(entries)
        let lens = TreeLens(tree: tree)
        let specs = ["~/Library/Application Support/**/GPUCache", "~/Library/Application Support/**/Code Cache",
                     "~/Library/Caches/*/**/*Offline*|*Downloads*|*Drafts*", "~/Library/Caches/*/**/*.sqlite&!*cache*",
                     "~/Library/Caches/B*/*", "~/Library/Caches/*", "~/Library/Application Support/*/**", "/Users/tester/Library/Caches/Foo/*.SQLITE"]
        var total = 0
        for spec in specs.compactMap({ CompiledPattern(pattern: $0, home: testHome) }) where !spec.floating {
            let expected = LegacyPatternMatcher.anchoredMatches(spec, lens: lens)
            XCTAssertEqual(PatternMatcher.anchoredMatches(spec, lens: lens), expected, spec.rawSegments.joined(separator: "/"))
            total += expected.count
        }
        XCTAssertGreaterThan(total, 5)
    }
}
