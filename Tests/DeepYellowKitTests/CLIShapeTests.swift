import DYAnalysis
import DYCore
import XCTest

@testable import DeepYellowKit

final class CLIShapeTests: XCTestCase {
    /// `shape` parses with and without options.
    func testParser() throws {
        XCTAssertEqual(try CLIParser.parse(["shape", "/some/path"]), .shape(path: "/some/path", json: false))
        XCTAssertEqual(try CLIParser.parse(["shape", "/some/path", "--json"]), .shape(path: "/some/path", json: true))
        XCTAssertEqual(try CLIParser.parse(["shape", "--help"]), .help(topic: "shape"))
        XCTAssertThrowsError(try CLIParser.parse(["shape"]))
    }

    /// Neither format contains a name from the tree, and the only path is the typed one.
    func testRenderedOutputHasNoNames() {
        let tree = SyntheticTree.make(seed: 42, scale: 1, rootPath: "/Users/demo")
        let report = TreeShape.measure(tree)
        let info = ShapeRunInfo(files: report.files, scanSeconds: 2, peakResidentBytes: 1 << 30, cores: 8)
        let typed = "/typed/folder"
        let outputs = [CLIShape.text(report, info: info, path: typed), CLIShape.json(report, info: info, path: typed)]
        var names = Set<String>()
        for id in 1..<tree.count where names.count < 400 { names.insert(tree.name(NodeID(id))) }
        for output in outputs {
            XCTAssertTrue(output.contains(typed))
            XCTAssertFalse(output.contains("/Users/demo"))
            for name in names where name.count > 3 { XCTAssertFalse(output.contains(name), "output contains a tree name: \(name)") }
        }
        XCTAssertTrue(outputs[0].contains("cores                8"))
        XCTAssertTrue(outputs[1].contains("\"cores\" : 8"))
    }

    /// The help says no names are printed.
    func testHelpPromisesNoNames() {
        XCTAssertTrue(CLIHelp.text(topic: "shape").contains("no file or folder names"))
    }
}
