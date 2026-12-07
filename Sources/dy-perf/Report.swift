import Foundation

/// The best time of one phase.
struct PhaseResult: Codable {
    let name: String
    let thread: String
    let milliseconds: Double
}

/// Everything dy-perf prints.
struct Summary: Codable {
    let files: Int
    let nodes: Int
    let buildSeconds: Double
    let bytesPerNode: Double
    let peakResidentBytes: UInt64
    let repeats: Int
    let phases: [PhaseResult]
    let notMeasured: [String]

    /// Aligned plain-text table followed by the totals.
    func text() -> String {
        var lines = ["dy-perf: \(files) files, best of \(repeats)", ""]
        for row in phases {
            let name = row.name.padding(toLength: 50, withPad: " ", startingAt: 0)
            lines.append(name + String(format: " %10.1f ms  ", row.milliseconds) + row.thread)
        }
        lines.append("")
        lines.append(String(format: "nodes             %d", nodes))
        lines.append(String(format: "bytes per node    %.1f (resident after build / nodes)", bytesPerNode))
        lines.append(String(format: "peak resident     %.1f MB", Double(peakResidentBytes) / 1_048_576))
        lines.append(String(format: "tree build        %.2f s", buildSeconds))
        lines.append("not measured      " + (notMeasured.isEmpty ? "none" : notMeasured.joined(separator: ", ")))
        return lines.joined(separator: "\n")
    }

    /// The same data as one JSON object.
    func json() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? String(decoding: encoder.encode(self), as: UTF8.self)) ?? "{}"
    }
}
