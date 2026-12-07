import DYAnalysis
import DYCore
import Foundation

/// What the machine did while `shape` ran. Numbers only.
public struct ShapeRunInfo: Equatable, Codable {
    public var scanSeconds: Double
    public var filesPerSecond: Double
    public var peakResidentBytes: UInt64
    public var cores: Int

    /// Creates the run facts; `filesPerSecond` is derived from `files` and `scanSeconds`.
    public init(files: Int, scanSeconds: Double, peakResidentBytes: UInt64, cores: Int) {
        self.scanSeconds = scanSeconds
        self.filesPerSecond = scanSeconds > 0 ? Double(files) / scanSeconds : 0
        self.peakResidentBytes = peakResidentBytes
        self.cores = cores
    }
}

/// Builds and prints the `shape` report. It never prints a name; the only path is the one the user typed.
public enum CLIShape {
    /// The peak resident memory of this process, in bytes.
    public static func peakResidentBytes() -> UInt64 {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return UInt64(max(0, usage.ru_maxrss))
    }

    /// Plain-text report: counts and distributions only.
    public static func text(_ report: TreeShapeReport, info: ShapeRunInfo, path: String) -> String {
        var lines = ["Shape of \(path)", ""]
        lines.append("files                \(Format.count(report.files))")
        lines.append("folders              \(Format.count(report.directories))")
        lines.append("size on disk         \(Format.bytes(report.totalBytes))")
        lines.append("name bytes           \(Format.bytes(UInt64(report.nameBytes)))")
        lines.append("deepest level        \(report.maxDepth)")
        lines.append("folder entries       p50 \(report.folderWidthP50), p90 \(report.folderWidthP90), p99 \(report.folderWidthP99), max \(report.folderWidthMax)")
        lines.append("folders > 10,000     \(report.foldersOverTenThousand)")
        lines.append("may share blocks     \(String(format: "%.1f", report.mayShareBlocksShare * 100))% of files")
        lines.append("hard link copies     \(report.hardlinkDuplicates)")
        lines.append("clone copies         \(report.cloneDuplicates)")
        lines.append("unreadable folders   \(report.unreadable)")
        lines.append("")
        lines.append("file sizes")
        for (label, count) in zip(TreeShapeReport.sizeBucketLabels, report.fileSizeHistogram) {
            lines.append("  \(label.padding(toLength: 6, withPad: " ", startingAt: 0)) \(count)")
        }
        lines.append("")
        lines.append("nodes by depth")
        for (depth, count) in report.depthHistogram.enumerated() { lines.append("  \(depth) \(count)") }
        lines.append("")
        lines.append("scan seconds         \(String(format: "%.2f", info.scanSeconds))")
        lines.append("files per second     \(Format.count(Int(info.filesPerSecond)))")
        lines.append("peak memory          \(Format.bytes(info.peakResidentBytes))")
        lines.append("cores                \(info.cores)")
        return lines.joined(separator: "\n") + "\n"
    }

    /// The same report as one JSON object with sorted keys.
    public static func json(_ report: TreeShapeReport, info: ShapeRunInfo, path: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let reportData = try? encoder.encode(report), let infoData = try? encoder.encode(info),
              let reportObject = try? JSONSerialization.jsonObject(with: reportData),
              let infoObject = try? JSONSerialization.jsonObject(with: infoData) else { return "{}\n" }
        return CLIRender.json(["path": path, "shape": reportObject, "run": infoObject])
    }
}
