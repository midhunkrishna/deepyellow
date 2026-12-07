import Foundation

/// Command-line options of dy-perf.
struct Options {
    var files = 1_000_000
    var seed: UInt64 = 7
    var json = false
    var repeats = 3

    /// Parses `--files N [--seed N] [--json] [--repeat N]`. Returns nil and prints usage on bad input.
    static func parse(_ arguments: [String]) -> Options? {
        var options = Options()
        var index = 0
        func value() -> String? { index += 1; return index < arguments.count ? arguments[index] : nil }
        while index < arguments.count {
            switch arguments[index] {
            case "--files": guard let text = value(), let number = Int(text), number > 0 else { return usage() }; options.files = number
            case "--seed": guard let text = value(), let number = UInt64(text) else { return usage() }; options.seed = number
            case "--repeat": guard let text = value(), let number = Int(text), number > 0 else { return usage() }; options.repeats = number
            case "--json": options.json = true
            default: return usage()
            }
            index += 1
        }
        return options
    }

    /// Prints the usage line to standard error and returns nil.
    private static func usage() -> Options? {
        FileHandle.standardError.write(Data("usage: dy-perf [--files N] [--seed N] [--repeat N] [--json]\n".utf8))
        return nil
    }
}
